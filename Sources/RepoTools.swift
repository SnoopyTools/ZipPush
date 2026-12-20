import SwiftUI

// MARK: - Workflow template

enum WorkflowTemplate {
    static let path = ".github/workflows/build.yml"

    /// Builds an unsigned IPA on every push to main and publishes it to Releases.
    /// Handles plain Xcode projects, XcodeGen project.yml, and zips committed to the repo.
    static let build = #"""
name: Build & Release

on:
  push:
    branches: [main]
  workflow_dispatch:        # adds a "Run workflow" button in the Actions tab

permissions:
  contents: write           # needed to create Releases

jobs:
  build:
    runs-on: macos-15
    steps:
      - uses: actions/checkout@v4

      # If you committed a .zip of your project, unpack it first
      - name: Unzip uploaded source (if any)
        run: |
          shopt -s nullglob
          for z in *.zip; do
            echo "Extracting $z"
            unzip -oq "$z" -d .
          done

      # No .xcodeproj but an XcodeGen project.yml? Generate the project.
      - name: Generate project (XcodeGen)
        run: |
          if [ -z "$(find . -name '*.xcodeproj' -not -path './build/*' | head -n1)" ]; then
            SPEC=$(find . -name project.yml -not -path './.github/*' | head -n1)
            if [ -n "$SPEC" ]; then
              brew install xcodegen
              (cd "$(dirname "$SPEC")" && xcodegen generate)
            fi
          fi

      - name: Build unsigned IPA
        run: |
          PROJ=$(find . -name "*.xcodeproj" -not -path "*/Pods/*" -not -path "*/.build/*" -not -path "./build/*" | head -n1)
          if [ -z "$PROJ" ]; then echo "No .xcodeproj or project.yml found"; exit 1; fi
          echo "Project: $PROJ"
          SCHEME=$(xcodebuild -list -project "$PROJ" -json 2>/dev/null | python3 -c "import sys,json;p=json.load(sys.stdin)['project'];print((p.get('schemes') or [p['name']])[0])")
          echo "Scheme: $SCHEME"

          xcodebuild -project "$PROJ" -scheme "$SCHEME" \
            -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
            -derivedDataPath build \
            CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
            build

          APP=$(find build/Build/Products/Release-iphoneos -maxdepth 1 -name "*.app" | head -n1)
          mkdir -p Payload
          cp -R "$APP" Payload/
          zip -qry "${SCHEME}.ipa" Payload
          ls -lh *.ipa

      - name: Publish to GitHub Releases
        uses: softprops/action-gh-release@v2
        with:
          tag_name: build-${{ github.run_number }}
          name: Build ${{ github.run_number }}
          files: "*.ipa"
          make_latest: true

"""#
}

// MARK: - API

struct WorkflowPermissions: Decodable {
    let defaultWorkflowPermissions: String
    let canApprovePullRequestReviews: Bool
    var canWrite: Bool { defaultWorkflowPermissions == "write" }
    enum CodingKeys: String, CodingKey {
        case defaultWorkflowPermissions = "default_workflow_permissions"
        case canApprovePullRequestReviews = "can_approve_pull_request_reviews"
    }
}

extension GitHubAPI {
    func workflowPermissions(_ repo: String) async throws -> WorkflowPermissions {
        try await decoded(WorkflowPermissions.self, "GET", "/repos/\(repo)/actions/permissions/workflow")
    }

    /// Settings → Actions → General → Workflow permissions. Needs repo scope (or Administration: write).
    func setWorkflowPermissions(_ repo: String, write: Bool, canApprove: Bool) async throws {
        try await json("PUT", "/repos/\(repo)/actions/permissions/workflow",
                       ["default_workflow_permissions": write ? "write" : "read",
                        "can_approve_pull_request_reviews": canApprove])
    }

    /// The blob SHA of a file, or nil if it doesn't exist (or the repo is empty).
    func fileSHA(_ repo: String, path: String, ref: String) async throws -> String? {
        let (data, http) = try await raw("GET", "/repos/\(repo)/contents/\(path.pathEscaped)?ref=\(ref.queryEscaped)")
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else { throw error(data, http) }
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return obj?["sha"] as? String
    }

    /// Git has no empty folders, so a folder is made by adding a .gitkeep inside it.
    func createFolder(_ repo: String, path: String, branch: String) async throws {
        try await putFile(repo, path: path + "/.gitkeep", branch: branch, data: Data("\n".utf8), sha: nil,
                          message: "Create folder \((path as NSString).lastPathComponent)")
    }

    /// Deletes a folder and everything in it as one commit. Returns how many files were removed.
    @discardableResult
    func deleteFolder(_ repo: String, path: String, branch: String, message: String) async throws -> Int {
        let pusher = Pusher(api: self, repo: repo)
        guard let head = try await pusher.head(branch) else { throw PushError.noBase }
        let commit = try await json("GET", "/repos/\(repo)/git/commits/\(head)")
        guard let baseTree = (commit["tree"] as? [String: Any])?["sha"] as? String else { throw PushError.badReply("commit") }
        let tree = try await json("GET", "/repos/\(repo)/git/trees/\(baseTree)?recursive=1")
        if tree["truncated"] as? Bool == true {
            throw GitHubError(status: 0, message: "This repo is too big to delete a folder in one commit.")
        }
        let prefix = path + "/"
        let entries = (tree["tree"] as? [[String: Any]] ?? []).filter {
            ($0["type"] as? String) != "tree" && (($0["path"] as? String)?.hasPrefix(prefix) ?? false)
        }
        guard !entries.isEmpty else { throw GitHubError(status: 0, message: "That folder is already empty.") }
        let deletions: [[String: Any]] = entries.map {
            ["path": $0["path"] ?? "", "mode": $0["mode"] ?? "100644", "type": $0["type"] ?? "blob", "sha": NSNull()]
        }
        let newTree = try await json("POST", "/repos/\(repo)/git/trees", ["base_tree": baseTree, "tree": deletions])
        guard let treeSHA = newTree["sha"] as? String else { throw PushError.badReply("tree") }
        let c = try await json("POST", "/repos/\(repo)/git/commits", ["message": message, "tree": treeSHA, "parents": [head]])
        guard let commitSHA = c["sha"] as? String else { throw PushError.badReply("commit") }
        try await json("PATCH", "/repos/\(repo)/git/refs/heads/\(Pusher.escape(branch))", ["sha": commitSHA, "force": false])
        return entries.count
    }
}

// MARK: - Add build workflow

struct AddWorkflowSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let repo: Repo
    let branch: String
    var onDone: () -> Void = {}

    @State private var setWrite = true
    @State private var exists = false
    @State private var busy = false
    @State private var error: String?
    @State private var done: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label {
                        Text(WorkflowTemplate.path).font(.callout.monospaced())
                    } icon: {
                        Image(systemName: "gearshape.2.fill").foregroundStyle(Theme.indigo)
                    }
                } footer: {
                    Text("Builds an unsigned IPA on every push to main and publishes it to Releases. Works with Xcode projects, XcodeGen project.yml files, and zips uploaded to the repo. Commits to \(branch).")
                }
                if exists {
                    Section {
                        Label("This repo already has a build.yml. Adding replaces it.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                Section {
                    Toggle("Allow builds to publish releases", isOn: $setWrite)
                } footer: {
                    Text("Sets the repo's workflow permissions to Read and write. Without it, the release step fails.")
                }
                Section {
                    DisclosureGroup("Preview workflow") {
                        ScrollView(.horizontal) {
                            Text(WorkflowTemplate.build).font(.caption2.monospaced()).textSelection(.enabled)
                        }
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                if let done { Section { Label(done, systemImage: "checkmark.circle.fill").foregroundStyle(.green) } }
            }
            .themedBackground()
            .navigationTitle("Add build workflow")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(done == nil ? "Cancel" : "Close") { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else if done == nil { Button(exists ? "Replace" : "Add") { add() } }
                }
            }
            .task {
                if let api = state.api, let sha = try? await api.fileSHA(repo.fullName, path: WorkflowTemplate.path, ref: branch) {
                    exists = sha != nil
                }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private func add() {
        guard let api = state.api else { return }
        busy = true
        error = nil
        Task {
            var notes: [String] = []
            // Permissions first: committing the workflow starts a build straight away.
            if setWrite {
                do {
                    let current = try? await api.workflowPermissions(repo.fullName)
                    try await api.setWorkflowPermissions(repo.fullName, write: true,
                                                         canApprove: current?.canApprovePullRequestReviews ?? false)
                    notes.append("Workflow permissions set to Read and write.")
                } catch {
                    notes.append("Couldn't change permissions (\(error.localizedDescription)). Set them in Workflow permissions.")
                }
            }
            do {
                let sha = try await api.fileSHA(repo.fullName, path: WorkflowTemplate.path, ref: branch)
                try await api.putFile(repo.fullName, path: WorkflowTemplate.path, branch: branch,
                                      data: Data(WorkflowTemplate.build.utf8), sha: sha,
                                      message: sha == nil ? "Add build workflow" : "Update build workflow")
                notes.insert("Workflow committed to \(branch). A build starts on the next push to main.", at: 0)
                done = notes.joined(separator: "\n")
                onDone()
            } catch {
                var msg = error.localizedDescription
                if let gh = error as? GitHubError, [403, 404].contains(gh.status) {
                    msg += "\nAdding workflow files needs a token with the workflow scope."
                }
                self.error = msg
            }
            busy = false
        }
    }
}

// MARK: - Workflow permissions

struct WorkflowPermissionsView: View {
    @EnvironmentObject var state: AppState
    let repo: Repo
    @State private var loaded: WorkflowPermissions?
    @State private var write = false
    @State private var canApprove = false
    @State private var loading = true
    @State private var saving = false
    @State private var error: String?
    @State private var saved = false

    private var changed: Bool {
        guard let loaded else { return false }
        return loaded.canWrite != write || loaded.canApprovePullRequestReviews != canApprove
    }

    var body: some View {
        Form {
            if loading {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
            } else if loaded != nil {
                Section {
                    Picker("Workflow permissions", selection: $write) {
                        Text("Read repository contents").tag(false)
                        Text("Read and write").tag(true)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Default GITHUB_TOKEN permissions")
                } footer: {
                    Text("Read and write lets builds create releases and push commits. Workflows that ask for permissions in their file (like contents: write) still need this set to Read and write.")
                }
                Section {
                    Toggle("Allow Actions to create and approve pull requests", isOn: $canApprove)
                }
                Section {
                    Button { save() } label: {
                        HStack {
                            Text("Save")
                            if saving { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(!changed || saving)
                    if saved { Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .themedBackground()
        .navigationTitle("Workflow permissions")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let api = state.api else { return }
        loading = loaded == nil
        do {
            let p = try await api.workflowPermissions(repo.fullName)
            loaded = p
            write = p.canWrite
            canApprove = p.canApprovePullRequestReviews
            error = nil
        } catch {
            self.error = error.localizedDescription + "\nChanging this needs admin access to the repo and a token with the repo scope."
        }
        loading = false
    }

    private func save() {
        guard let api = state.api else { return }
        saving = true
        saved = false
        error = nil
        Task {
            do {
                try await api.setWorkflowPermissions(repo.fullName, write: write, canApprove: canApprove)
                loaded = try await api.workflowPermissions(repo.fullName)
                saved = true
            } catch {
                self.error = error.localizedDescription
            }
            saving = false
        }
    }
}

// MARK: - Swipe / long-press delete

struct DeleteActions: ViewModifier {
    let item: ContentItem
    let onDelete: (ContentItem) -> Void

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button { onDelete(item) } label: { Label("Delete", systemImage: "trash") }
                    .tint(.red)
            }
            .contextMenu {
                Button(role: .destructive) { onDelete(item) } label: {
                    Label(item.type == "dir" ? "Delete folder" : "Delete file", systemImage: "trash")
                }
            }
    }
}
