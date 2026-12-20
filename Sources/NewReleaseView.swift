import SwiftUI
import UniformTypeIdentifiers

/// Creates a release (or adds to one with the same tag) and uploads files to it.
/// Files can come from a build artifact or be picked from Files.
struct NewReleaseView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let repo: Repo
    var onPublished: () -> Void = {}

    @State private var files: [ReleaseFile]
    @State private var tag: String
    @State private var name: String
    @State private var target: String
    @State private var notes: String
    @State private var prerelease = false
    @State private var makeLatest = true

    @State private var showPicker = false
    @State private var showArtifacts = false
    @State private var publishing = false
    @State private var progress: Double = 0
    @State private var status = ""
    @State private var error: String?
    @State private var done: URL?

    init(repo: Repo, request: PublishRequest? = nil, onPublished: @escaping () -> Void = {}) {
        self.repo = repo
        self.onPublished = onPublished
        _files = State(initialValue: request?.files ?? [])
        _tag = State(initialValue: request?.tag ?? "")
        _name = State(initialValue: request?.name ?? "")
        _target = State(initialValue: request?.target ?? (repo.defaultBranch ?? "main"))
        _notes = State(initialValue: request?.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                if let done { doneSection(done) } else { formSections }
            }
            .themedBackground()
            .navigationTitle("Publish release")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(done == nil ? "Cancel" : "Done") { dismiss() }.disabled(publishing)
                }
            }
            .filePicker(isPresented: $showPicker, types: [.item], multiple: true) { urls in
                addPicked(urls)
            }
            .sheet(isPresented: $showArtifacts) {
                ArtifactChooser(repo: repo) { picked in files += picked }
                    .environmentObject(state)
            }
        }
        .interactiveDismissDisabled(publishing)
    }

    @ViewBuilder private var formSections: some View {
        Section {
            field("Tag", text: $tag, icon: "tag.fill", color: .orange)
            field("Title", text: $name, icon: "textformat", color: .blue)
            field("Branch or commit", text: $target, icon: "arrow.triangle.branch", color: .teal)
        } footer: {
            Text("If a release with this tag already exists, the files are added to it and any with the same name are replaced.")
        }
        Section("Notes") {
            TextField("Release notes (optional)", text: $notes, axis: .vertical).lineLimit(3...8)
        }
        Section {
            Toggle("Pre-release", isOn: $prerelease)
            Toggle("Mark as latest", isOn: $makeLatest).disabled(prerelease)
        }
        filesSection
        Section {
            if publishing {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: progress).tint(Theme.purple)
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                GradientRowButton("Publish to \(repo.name)", systemImage: "paperplane.fill") { publish() }
                    .disabled(files.isEmpty || tag.trimmed.isEmpty)
            }
        }
        if let error { Section { Text(error).foregroundStyle(.red) } }
    }

    @ViewBuilder private var filesSection: some View {
        Section {
            ForEach($files) { $f in
                HStack {
                    IconBadge(systemImage: fileIcon(f.name), color: Theme.indigo, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        TextField("File name", text: $f.name)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Text(sizeString(f.size)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { files.remove(atOffsets: $0) }
            .disabled(publishing)
            Button { showArtifacts = true } label: {
                IconLabel("Add from a build artifact", systemImage: "archivebox.fill", color: Theme.indigo)
            }
            .disabled(publishing)
            Button { showPicker = true } label: {
                IconLabel("Add files…", systemImage: "folder.fill.badge.plus", color: .blue)
            }
            .disabled(publishing)
        } header: {
            Text("Files (\(files.count))")
        } footer: {
            Text("Swipe a file to remove it. Tap its name to rename it.")
        }
    }

    private func field(_ title: String, text: Binding<String>, icon: String, color: Color) -> some View {
        Label {
            TextField(title, text: text).textInputAutocapitalization(.never).autocorrectionDisabled()
        } icon: { IconBadge(systemImage: icon, color: color) }
    }

    @ViewBuilder private func doneSection(_ url: URL) -> some View {
        Section {
            Label("Published!", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.headline)
            Text("\(files.count) file\(files.count == 1 ? "" : "s") on \(tag.trimmed)").foregroundStyle(.secondary)
            Button { openURL(url) } label: { IconLabel("View release on GitHub", systemImage: "safari.fill", color: .blue) }
            Button {
                UIPasteboard.general.string = url.absoluteString
            } label: { IconLabel("Copy release link", systemImage: "link", color: .gray) }
        }
    }

    private func addPicked(_ urls: [URL]) {
        error = nil
        for url in urls {
            do {
                let local = try ZipImport.copyIn(url)
                files.append(ReleaseFile(url: local, name: local.lastPathComponent))
            } catch {
                self.error = "Couldn't add \(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
    }

    private func publish() {
        guard let api = state.api else { return }
        let repoName = repo.fullName
        let draft = ReleaseDraft(tag: tag.trimmed, name: name.trimmed, notes: notes, target: target.trimmed,
                                 prerelease: prerelease, makeLatest: makeLatest && !prerelease)
        let names = files.map { $0.name.trimmed.replacingOccurrences(of: "/", with: "-") }
        if Set(names).count != names.count {
            error = "Two files have the same name. Rename one first."
            return
        }
        if names.contains(where: \.isEmpty) {
            error = "A file has no name."
            return
        }
        publishing = true
        error = nil
        progress = 0
        Task {
            do {
                status = "Creating release \(draft.tag)…"
                let release: Release
                if let existing = try await api.release(repoName, tag: draft.tag) {
                    release = existing
                } else {
                    release = try await api.createRelease(repoName, draft)
                }
                let total = Double(files.count)
                for (i, file) in files.enumerated() {
                    let base = Double(i)
                    status = "Uploading \(names[i]) (\(i + 1) of \(files.count))…"
                    try await api.uploadAsset(repoName, release: release, file: file.url, name: names[i]) { p in
                        Task { @MainActor in progress = (base + p) / total }
                    }
                }
                progress = 1
                done = release.htmlURL
                onPublished()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                self.error = error.localizedDescription
            }
            publishing = false
        }
    }
}

/// Lists recent artifacts to add their files (or the zip itself) to a release.
private struct ArtifactChooser: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let repo: Repo
    let onAdd: ([ReleaseFile]) -> Void
    @State private var artifacts: [Artifact] = []
    @State private var loading = true
    @State private var busyID: Int?
    @State private var error: String?
    @State private var chosen: Artifact?

    var body: some View {
        NavigationStack {
            List {
                if let error { Text(error).foregroundStyle(.red) }
                if !loading && artifacts.isEmpty && error == nil {
                    Text("No build artifacts in \(repo.name).").foregroundStyle(.secondary)
                }
                ForEach(artifacts.filter { !$0.expired }) { a in
                    Button { chosen = a } label: {
                        HStack {
                            IconBadge(systemImage: "archivebox.fill", color: Theme.indigo, size: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(a.name).foregroundStyle(.primary)
                                Text([sizeString(a.sizeInBytes), a.workflowRun?.headBranch, timeAgo(a.createdAt)]
                                    .compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if busyID == a.id { ProgressView() }
                        }
                    }
                    .disabled(busyID != nil)
                }
            }
            .themedBackground()
            .overlay { if loading { ProgressView() } }
            .navigationTitle("Build artifacts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .confirmationDialog(chosen?.name ?? "", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
                                titleVisibility: .visible) {
                Button("Add the files inside") { if let a = chosen { add(a, asZip: false) } }
                Button("Add the .zip") { if let a = chosen { add(a, asZip: true) } }
            }
            .task { await load() }
        }
    }

    private func add(_ a: Artifact, asZip: Bool) {
        guard let api = state.api else { return }
        busyID = a.id
        error = nil
        Task {
            do {
                if asZip {
                    let zip = try await api.downloadArtifactZip(a)
                    onAdd([ReleaseFile(url: zip, name: zip.lastPathComponent)])
                } else {
                    let files = releaseFiles(in: try await api.downloadArtifact(a))
                    guard !files.isEmpty else { throw GitHubError(status: 0, message: "The artifact is empty.") }
                    onAdd(files)
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            busyID = nil
        }
    }

    private func load() async {
        guard let api = state.api else { return }
        defer { loading = false }
        do { artifacts = try await api.artifacts(repo.fullName) } catch { self.error = error.localizedDescription }
    }
}
