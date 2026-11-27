import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
struct ZipPushApp: App {
    @StateObject private var state = AppState()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                .onOpenURL { state.receive($0) }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        if state.token == nil {
            NavigationStack { LoginView() }
        } else {
            RepoListView()
        }
    }
}

// MARK: - Login

struct LoginView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openURL) private var openURL
    @AppStorage("oauthClientID") private var clientID = ""
    @State private var tokenText = ""
    @State private var device: DeviceCode?
    @State private var flowTask: Task<Void, Never>?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                if let device {
                    VStack(spacing: 12) {
                        Text("Enter this code on GitHub").font(.subheadline).foregroundStyle(.secondary)
                        Text(device.userCode)
                            .font(.system(size: 34, weight: .bold, design: .monospaced))
                            .textSelection(.enabled)
                        HStack {
                            Button("Copy code") { UIPasteboard.general.string = device.userCode }
                            Button("Open GitHub") {
                                UIPasteboard.general.string = device.userCode
                                openURL(device.verificationURI)
                            }
                        }
                        .buttonStyle(.bordered)
                        ProgressView("Waiting for approval…")
                        Button("Cancel", role: .cancel) { flowTask?.cancel() }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                } else {
                    TextField("OAuth App client ID", text: $clientID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    Button("Sign in with GitHub") { startDeviceFlow() }
                        .disabled(clientID.trimmed.isEmpty || busy)
                }
            } header: {
                Text("Sign in with GitHub")
            } footer: {
                Text("On github.com go to Settings → Developer settings → OAuth Apps → New OAuth App (any homepage/callback URL), tick “Enable Device Flow”, then paste its Client ID here.")
            }

            Section {
                SecureField("ghp_… or github_pat_…", text: $tokenText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Sign in with token") { signInWithToken() }
                    .disabled(tokenText.trimmed.isEmpty || busy)
            } header: {
                Text("Or use a personal access token")
            } footer: {
                Text("Classic token: tick the repo and workflow scopes. Fine-grained token: Contents, Workflows and Administration set to read & write.")
            }

            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("ZipPush")
        .onDisappear { flowTask?.cancel() }
    }

    private func startDeviceFlow() {
        error = nil
        busy = true
        let id = clientID.trimmed
        flowTask = Task {
            do {
                let code = try await DeviceFlow.start(clientID: id)
                device = code
                let token = try await DeviceFlow.poll(clientID: id, code: code)
                try await state.signIn(token: token)
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
            device = nil
            busy = false
        }
    }

    private func signInWithToken() {
        error = nil
        busy = true
        let token = tokenText.trimmed
        Task {
            do { try await state.signIn(token: token) } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}

// MARK: - Repo list

struct RepoListView: View {
    @EnvironmentObject var state: AppState
    @State private var repos: [Repo] = []
    @State private var loading = false
    @State private var error: String?
    @State private var search = ""
    @State private var showNew = false
    @State private var path: [Repo] = []

    private var filtered: [Repo] {
        search.isEmpty ? repos : repos.filter { $0.fullName.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let warn = state.scopeWarning {
                    Label(warn, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                if let zip = state.pendingZip {
                    Label("\(zip.lastPathComponent) is ready — pick a repo", systemImage: "doc.zipper")
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
                Section {
                    ForEach(filtered) { repo in
                        NavigationLink(value: repo) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(repo.name).font(.headline)
                                    if repo.isPrivate {
                                        Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Text(repo.fullName).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .overlay { if loading && repos.isEmpty { ProgressView() } }
            .searchable(text: $search, prompt: "Search repos")
            .refreshable { await load() }
            .navigationTitle(state.user?.login ?? "Repos")
            .navigationDestination(for: Repo.self) { RepoView(repo: $0) }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showNew = true } label: { Image(systemName: "plus") }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Button("Sign out", role: .destructive) { state.signOut() }
                    } label: {
                        Image(systemName: "person.crop.circle")
                    }
                }
            }
            .sheet(isPresented: $showNew) {
                NewRepoView { repo in
                    repos.insert(repo, at: 0)
                    path = [repo]
                }
            }
            .task { if repos.isEmpty { await load() } }
        }
    }

    private func load() async {
        guard let api = state.api else { return }
        loading = true
        defer { loading = false }
        do {
            repos = try await api.repos()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct NewRepoView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    var onCreate: (Repo) -> Void
    @State private var name = ""
    @State private var desc = ""
    @State private var isPrivate = true
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Description (optional)", text: $desc)
                Toggle("Private", isOn: $isPrivate)
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("New repo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Create") { create() }.disabled(name.trimmed.isEmpty)
                    }
                }
            }
        }
    }

    private func create() {
        guard let api = state.api else { return }
        busy = true
        error = nil
        Task {
            do {
                let repo = try await api.createRepo(name: name.trimmed, description: desc.trimmed, isPrivate: isPrivate)
                dismiss()
                onCreate(repo)
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

// MARK: - Push

struct PushView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openURL) private var openURL
    let repo: Repo
    let initialBranch: String?

    init(repo: Repo, initialBranch: String? = nil) {
        self.repo = repo
        self.initialBranch = initialBranch
    }

    @State private var zip: ExtractedZip?
    @State private var loadingZip = false
    @State private var flatten = true
    @State private var files: [LocalFile] = []
    @State private var branch = ""
    @State private var message = ""
    @State private var showImporter = false
    @State private var askMode = false
    @State private var pushing = false
    @State private var progress = 0.0
    @State private var status = ""
    @State private var resultURL: URL?
    @State private var error: String?

    private var totalSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(files.reduce(0) { $0 + $1.size }), countStyle: .file)
    }

    var body: some View {
        Form {
            Section("Zip") {
                if loadingZip {
                    ProgressView("Unzipping…")
                } else {
                    Button { showImporter = true } label: {
                        Label(zip == nil ? "Choose zip…" : "Choose a different zip…", systemImage: "doc.zipper")
                    }
                    .disabled(pushing)
                }
                if let zip {
                    LabeledContent("File", value: zip.name + ".zip")
                    LabeledContent("Contents", value: "\(files.count) files · \(totalSize)")
                    if let w = zip.wrapperFolder {
                        Toggle("Use contents of “\(w)/”", isOn: $flatten).disabled(pushing)
                    }
                    DisclosureGroup("Show files") {
                        ForEach(files.prefix(300)) { f in
                            Text(f.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                        }
                        if files.count > 300 {
                            Text("…and \(files.count - 300) more").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("Commit") {
                TextField("Branch", text: $branch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Message", text: $message)
            }
            .disabled(pushing)

            Section {
                if pushing {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: progress)
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Button {
                        Task { await prepareToPush() }
                    } label: {
                        Label("Push to \(repo.name)", systemImage: "arrow.up.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(files.isEmpty || branch.trimmed.isEmpty || loadingZip)
                }
            }

            if let resultURL {
                Section {
                    Label("Pushed!", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("View commit") { openURL(resultURL) }
                    Button("Open repo") { openURL(repo.htmlURL) }
                }
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle(repo.name)
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.zip]) { result in
            switch result {
            case .success(let url): load(url)
            case .failure(let e): error = e.localizedDescription
            }
        }
        .confirmationDialog("\(repo.name) already has files", isPresented: $askMode, titleVisibility: .visible) {
            Button("Replace everything", role: .destructive) { start(.replace) }
            Button("Add & overwrite") { start(.merge) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Replace makes the repo match the zip exactly — files not in the zip are deleted. Add & overwrite keeps the other files.")
        }
        .onAppear {
            if branch.isEmpty { branch = initialBranch ?? repo.defaultBranch ?? "main" }
            if zip == nil, let pending = state.pendingZip {
                state.pendingZip = nil
                load(pending)
            }
        }
        .onChange(of: flatten) { _ in refreshFiles() }
        .onChange(of: state.pendingZip) { url in
            guard let url, !pushing else { return }
            state.pendingZip = nil
            load(url)
        }
    }

    private func load(_ url: URL) {
        error = nil
        resultURL = nil
        loadingZip = true
        Task {
            do {
                let local = try ZipImport.copyIn(url)
                let z = try await Task.detached { try ZipPrep.extract(local) }.value
                zip = z
                flatten = z.wrapperFolder != nil
                refreshFiles()
                if message.isEmpty || message.hasPrefix("Upload ") { message = "Upload \(z.name).zip" }
            } catch {
                self.error = "Couldn't open zip: \(error.localizedDescription)"
            }
            loadingZip = false
        }
    }

    private func refreshFiles() {
        guard let zip else { return }
        do { files = try zip.files(flatten: flatten) } catch { self.error = error.localizedDescription }
    }

    private func prepareToPush() async {
        guard let api = state.api else { return }
        error = nil
        resultURL = nil
        let pusher = Pusher(api: api, repo: repo.fullName)
        do {
            if try await pusher.repoHasCommits(defaultBranch: repo.defaultBranch ?? branch.trimmed) {
                askMode = true
            } else {
                start(.replace)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func start(_ mode: PushMode) {
        guard let api = state.api else { return }
        let pusher = Pusher(api: api, repo: repo.fullName)
        let files = self.files
        let branch = self.branch.trimmed
        let msg = message.trimmed.isEmpty ? "Upload via ZipPush" : message.trimmed
        let defaultBranch = repo.defaultBranch ?? branch
        pushing = true
        progress = 0
        status = "Starting…"
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            do {
                resultURL = try await pusher.push(files: files, branch: branch, defaultBranch: defaultBranch,
                                                  mode: mode, message: msg) { p, s in
                    progress = p
                    status = s
                }
            } catch {
                self.error = error.localizedDescription
            }
            pushing = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
