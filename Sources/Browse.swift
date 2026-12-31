import SwiftUI
import UIKit

// MARK: - Shared bits

struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// UITextView-based code viewer/editor: fast with big files, monospaced, no smart quotes or autocorrect.
struct CodeTextView: UIViewRepresentable {
    @Binding var text: String
    var editable: Bool

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.spellCheckingType = .no
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.smartInsertDeleteType = .no
        tv.alwaysBounceVertical = true
        tv.keyboardDismissMode = .interactive
        tv.textContainerInset = UIEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
        tv.delegate = context.coordinator
        tv.text = text
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        context.coordinator.parent = self
        tv.isEditable = editable
        if tv.text != text { tv.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CodeTextView
        init(_ parent: CodeTextView) { self.parent = parent }
        func textViewDidChange(_ tv: UITextView) { parent.text = tv.text }
    }
}

struct CommitSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let branch: String
    let onCommit: (String) async throws -> Void
    @State private var message: String
    @State private var busy = false
    @State private var error: String?

    init(title: String, branch: String, defaultMessage: String, onCommit: @escaping (String) async throws -> Void) {
        self.title = title
        self.branch = branch
        self.onCommit = onCommit
        _message = State(initialValue: defaultMessage)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Commit message", text: $message, axis: .vertical)
                } footer: {
                    Text("Commits straight to \(branch).")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .themedBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Commit") { commit() }.disabled(message.trimmed.isEmpty)
                    }
                }
            }
        }
        .presentationDetents([.medium])
        .interactiveDismissDisabled(busy)
    }

    private func commit() {
        busy = true
        error = nil
        Task {
            do {
                try await onCommit(message.trimmed)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

func fileIcon(_ name: String) -> String {
    switch (name as NSString).pathExtension.lowercased() {
    case "swift", "m", "h", "c", "cpp", "mm", "js", "ts", "py", "sh", "rb", "go", "rs", "java", "kt": return "chevron.left.forwardslash.chevron.right"
    case "png", "jpg", "jpeg", "gif", "heic", "webp", "svg": return "photo"
    case "zip", "ipa", "deb", "tar", "gz", "dylib": return "doc.zipper"
    case "md", "txt": return "doc.text"
    case "json", "plist", "yml", "yaml", "xml", "toml", "entitlements": return "curlybraces"
    default: return "doc"
    }
}

func sizeString(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

// MARK: - Repo hub

struct RepoView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openURL) private var openURL
    let onRename: (Repo) -> Void
    @State private var repo: Repo
    @State private var showRename = false
    @State private var branches: [String] = []
    @State private var branch = ""
    @State private var downloading = false
    @State private var share: SharedFile?
    @State private var error: String?
    @State private var urlCopied = false
    @State private var showAddWorkflow = false

    init(repo: Repo, onRename: @escaping (Repo) -> Void = { _ in }) {
        _repo = State(initialValue: repo)
        self.onRename = onRename
    }

    private var branchOptions: [String] {
        var b = branches
        if !branch.isEmpty && !b.contains(branch) { b.insert(branch, at: 0) }
        return b
    }

    var body: some View {
        List {
            Section { headerCard }
            if let zip = state.pendingZip {
                Section {
                    NavigationLink {
                        PushView(repo: repo, initialBranch: branch)
                    } label: {
                        IconLabel("Push \(zip.lastPathComponent) here", systemImage: "doc.zipper", color: Theme.purple)
                    }
                }
            }
            Section {
                Picker(selection: $branch) {
                    ForEach(branchOptions, id: \.self) { Text($0).tag($0) }
                } label: {
                    IconLabel("Branch", systemImage: "arrow.triangle.branch", color: .teal)
                }
                .pickerStyle(.menu)
            }
            Section {
                NavigationLink {
                    DirectoryView(repo: repo, branch: branch, path: "")
                } label: {
                    IconLabel("Browse code", systemImage: "chevron.left.forwardslash.chevron.right", color: .blue)
                }
                NavigationLink {
                    ActionsView(repo: repo, branch: branch)
                } label: {
                    IconLabel("Actions & builds", systemImage: "play.rectangle.on.rectangle.fill", color: .indigo)
                }
                NavigationLink {
                    ReleasesView(repo: repo)
                } label: {
                    IconLabel("Releases", systemImage: "shippingbox.fill", color: .orange)
                }
                NavigationLink {
                    PushView(repo: repo, initialBranch: branch)
                } label: {
                    IconLabel("Push a zip", systemImage: "arrow.up.doc.fill", color: Theme.purple)
                }
            }
            Section {
                Button { showAddWorkflow = true } label: {
                    IconLabel("Add build workflow", systemImage: "gearshape.2.fill", color: .mint)
                }
                .disabled(branch.isEmpty)
                NavigationLink {
                    WorkflowPermissionsView(repo: repo)
                } label: {
                    IconLabel("Workflow permissions", systemImage: "lock.shield.fill", color: .red)
                }
            } header: {
                Text("Builds")
            }
            Section {
                Button { downloadSource() } label: {
                    HStack {
                        IconLabel("Download source (.zip)", systemImage: "arrow.down.circle.fill", color: .green)
                        if downloading { Spacer(); ProgressView() }
                    }
                }
                .disabled(downloading || branch.isEmpty)
                Button { openURL(repo.htmlURL) } label: {
                    IconLabel("Open on GitHub", systemImage: "safari.fill", color: .gray)
                }
                Button { showRename = true } label: {
                    IconLabel("Rename repo", systemImage: "pencil", color: .blue)
                }
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .themedBackground()
        .navigationTitle(repo.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if branch.isEmpty { branch = repo.defaultBranch ?? "main" } }
        .task { await loadBranches() }
        .sheet(item: $share) { ShareSheet(url: $0.url) }
        .sheet(isPresented: $showRename) {
            RenameRepoSheet(repo: repo) { updated in
                repo = updated
                onRename(updated)
            }
            .environmentObject(state)
        }
        .sheet(isPresented: $showAddWorkflow) {
            AddWorkflowSheet(repo: repo, branch: branch).environmentObject(state)
        }
    }

    private func copyRepoURL() {
        UIPasteboard.general.string = repo.htmlURL.absoluteString
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation { urlCopied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            withAnimation { urlCopied = false }
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: repo.isPrivate ? "lock.fill" : "globe")
                Text(repo.isPrivate ? "Private" : "Public")
            }
            .font(.caption.bold())
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.white.opacity(0.22), in: Capsule())
            Text(repo.name).font(.title2.bold())
            Button(action: copyRepoURL) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(repo.htmlURL.absoluteString)
                        .font(.subheadline)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: urlCopied ? "checkmark.circle.fill" : "doc.on.doc")
                        .font(.footnote.bold())
                }
                .opacity(0.9)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button(action: copyRepoURL) { Label("Copy address", systemImage: "doc.on.doc") }
            }
            if urlCopied {
                Text("Address copied").font(.caption.bold()).transition(.opacity)
            }
            if let d = repo.description, !d.isEmpty {
                Text(d).font(.footnote).opacity(0.92)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Theme.gradient, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
    }

    private func loadBranches() async {
        guard let api = state.api else { return }
        if let b = try? await api.branches(repo.fullName), !b.isEmpty { branches = b }
    }

    private func downloadSource() {
        guard let api = state.api else { return }
        downloading = true
        error = nil
        let b = branch
        Task {
            do {
                let url = try await api.download("/repos/\(repo.fullName)/zipball/\(b.pathEscaped)",
                                                 accept: "application/vnd.github+json",
                                                 fileName: "\(repo.name)-\(b).zip")
                share = SharedFile(url: url)
            } catch {
                self.error = error.localizedDescription
            }
            downloading = false
        }
    }
}

// MARK: - Code browser

struct DirectoryView: View {
    @EnvironmentObject var state: AppState
    let repo: Repo
    let branch: String
    let path: String
    @State private var items: [ContentItem] = []
    @State private var loading = false
    @State private var error: String?
    @State private var showNewFile = false
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var showAddWorkflow = false
    @State private var pendingDelete: ContentItem?
    @State private var busyNote: String?
    @State private var note: String?

    init(repo: Repo, branch: String, path: String) {
        self.repo = repo
        self.branch = branch
        self.path = path
    }

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(error.contains("empty") ? Color.secondary : Color.red)
            }
            ForEach(items) { item in
                switch item.type {
                case "dir":
                    NavigationLink {
                        DirectoryView(repo: repo, branch: branch, path: item.path)
                    } label: {
                        Label {
                            Text(item.name)
                        } icon: {
                            Image(systemName: "folder.fill").foregroundStyle(Theme.indigo)
                        }
                    }
                    .modifier(DeleteActions(item: item) { pendingDelete = $0 })
                case "file":
                    NavigationLink {
                        FileView(repo: repo, branch: branch, item: item)
                    } label: {
                        HStack {
                            Label {
                                Text(item.name)
                            } icon: {
                                Image(systemName: fileIcon(item.name)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(sizeString(item.size)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .modifier(DeleteActions(item: item) { pendingDelete = $0 })
                default:
                    Label(item.name, systemImage: item.type == "submodule" ? "shippingbox" : "link")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .themedBackground()
        .overlay { if loading && items.isEmpty && error == nil { ProgressView() } }
        .overlay {
            if let busyNote {
                ProgressView(busyNote)
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .disabled(busyNote != nil)
        .safeAreaInset(edge: .bottom) {
            if let note {
                Text(note)
                    .font(.footnote)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.bottom, 8)
            }
        }
        .navigationTitle(path.isEmpty ? repo.name : (path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(path.isEmpty ? repo.name : (path as NSString).lastPathComponent).font(.headline)
                    Text(branch).font(.caption2).foregroundStyle(.secondary)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { showNewFile = true } label: { Label("New file", systemImage: "doc.badge.plus") }
                    Button { newFolderName = ""; showNewFolder = true } label: {
                        Label("New folder", systemImage: "folder.badge.plus")
                    }
                    Divider()
                    Button { showAddWorkflow = true } label: {
                        Label("Add build workflow", systemImage: "gearshape.2.fill")
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
            }
        }
        .refreshable { await load() }
        .onAppear { Task { await load() } }
        .sheet(isPresented: $showNewFile) {
            NewFileView(repo: repo, branch: branch, folder: path) { Task { await load() } }
        }
        .sheet(isPresented: $showAddWorkflow) {
            AddWorkflowSheet(repo: repo, branch: branch) { Task { await load() } }.environmentObject(state)
        }
        .alert("New folder", isPresented: $showNewFolder) {
            TextField("Folder name (e.g. src/models)", text: $newFolderName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Create") { createFolder() }
        } message: {
            Text("GitHub doesn't keep empty folders, so a .gitkeep file is added inside it. Commits to \(branch).")
        }
        .confirmationDialog(Text(pendingDelete.map { "Delete \($0.name)?" } ?? "Delete?"),
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible,
                            presenting: pendingDelete) { item in
            Button(item.type == "dir" ? "Delete folder and commit" : "Delete and commit", role: .destructive) {
                delete(item)
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(item.type == "dir"
                 ? "Everything inside \(item.name) is removed in one commit to \(branch). You can restore it from the repo's history."
                 : "This commits the deletion to \(branch). You can restore it from the repo's history.")
        }
    }

    private func createFolder() {
        guard let api = state.api else { return }
        let name = newFolderName.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !name.isEmpty else { return }
        let full = path.isEmpty ? name : path + "/" + name
        busyNote = "Creating folder…"
        Task {
            do {
                try await api.createFolder(repo.fullName, path: full, branch: branch)
                flash("Created \(name)")
                await load()
            } catch {
                flash(error.localizedDescription)
            }
            busyNote = nil
        }
    }

    private func delete(_ item: ContentItem) {
        guard let api = state.api else { return }
        busyNote = "Deleting \(item.name)…"
        Task {
            do {
                if item.type == "dir" {
                    let n = try await api.deleteFolder(repo.fullName, path: item.path, branch: branch,
                                                       message: "Delete \(item.name)")
                    flash("Deleted \(item.name) (\(n) file\(n == 1 ? "" : "s"))")
                } else {
                    try await api.deleteFile(repo.fullName, path: item.path, branch: branch, sha: item.sha,
                                             message: "Delete \(item.name)")
                    flash("Deleted \(item.name)")
                }
                withAnimation { items.removeAll { $0.id == item.id } }
            } catch {
                flash(error.localizedDescription)
            }
            busyNote = nil
        }
    }

    private func flash(_ text: String) {
        withAnimation { note = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if note == text { withAnimation { note = nil } }
        }
    }

    private func load() async {
        guard let api = state.api else { return }
        loading = true
        defer { loading = false }
        do {
            items = try await api.contents(repo.fullName, path: path, ref: branch)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct FileView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    let repo: Repo
    let branch: String
    let item: ContentItem

    @State private var loading = true
    @State private var error: String?
    @State private var data: Data?
    @State private var text: String?
    @State private var image: UIImage?
    @State private var sha: String
    @State private var editing = false
    @State private var draft = ""
    @State private var showCommit = false
    @State private var confirmDelete = false
    @State private var share: SharedFile?
    @State private var savedNote: String?

    init(repo: Repo, branch: String, item: ContentItem) {
        self.repo = repo
        self.branch = branch
        self.item = item
        _sha = State(initialValue: item.sha)
    }

    private var webURL: URL? {
        URL(string: "https://github.com/\(repo.fullName)/blob/\(branch.pathEscaped)/\(item.path.pathEscaped)")
    }

    var body: some View {
        content
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(editing)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) {
                if let savedNote {
                    Label(savedNote, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .padding(8)
                        .background(.thinMaterial, in: Capsule())
                        .padding(.bottom, 8)
                }
            }
            .sheet(isPresented: $showCommit) {
                CommitSheet(title: "Commit changes", branch: branch, defaultMessage: "Update \(item.name)") { msg in
                    try await commit(message: msg)
                }
            }
            .confirmationDialog("Delete \(item.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete and commit", role: .destructive) { delete() }
            } message: {
                Text("This commits the deletion to \(branch). You can restore it from the repo's history.")
            }
            .sheet(item: $share) { ShareSheet(url: $0.url) }
            .task { await load() }
    }

    @ViewBuilder private var content: some View {
        if loading {
            ProgressView()
        } else if let error, data == nil {
            Text(error).foregroundStyle(.red).padding()
        } else if text != nil {
            CodeTextView(text: editing ? $draft : Binding(get: { text ?? "" }, set: { _ in }), editable: editing)
                .ignoresSafeArea(.container, edges: .bottom)
        } else if let image {
            ScrollView([.horizontal, .vertical]) { Image(uiImage: image) }
        } else {
            VStack(spacing: 12) {
                Image(systemName: fileIcon(item.name)).font(.system(size: 44)).foregroundStyle(.secondary)
                Text("Binary file · \(sizeString(data?.count ?? item.size))").foregroundStyle(.secondary)
                Button { shareFile() } label: { Label("Download", systemImage: "arrow.down.circle.fill") }
                    .buttonStyle(GradientButtonStyle())
                    .frame(maxWidth: 220)
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if editing {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { editing = false }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Commit") { showCommit = true }.disabled(draft == text)
            }
        } else {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if text != nil {
                        Button { draft = text ?? ""; editing = true } label: { Label("Edit", systemImage: "pencil") }
                    }
                    Button { shareFile() } label: { Label("Download / Share", systemImage: "square.and.arrow.up") }
                    if let webURL {
                        Button { UIPasteboard.general.string = webURL.absoluteString } label: { Label("Copy link", systemImage: "link") }
                        Button { openURL(webURL) } label: { Label("Open on GitHub", systemImage: "safari") }
                    }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .disabled(loading)
            }
        }
    }

    private func load() async {
        guard let api = state.api, data == nil else { return }
        do {
            let d = try await api.fileData(repo.fullName, path: item.path, ref: branch)
            data = d
            let isImage = ["png", "jpg", "jpeg", "gif", "heic", "webp"].contains((item.name as NSString).pathExtension.lowercased())
            if isImage, let img = UIImage(data: d) {
                image = img
            } else if !d.prefix(8000).contains(0), let s = String(data: d, encoding: .utf8) {
                text = s
            }
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func commit(message: String) async throws {
        guard let api = state.api else { return }
        let newData = Data(draft.utf8)
        sha = try await api.putFile(repo.fullName, path: item.path, branch: branch, data: newData, sha: sha, message: message)
        text = draft
        data = newData
        editing = false
        flash("Committed to \(branch)")
    }

    private func delete() {
        guard let api = state.api else { return }
        Task {
            do {
                try await api.deleteFile(repo.fullName, path: item.path, branch: branch, sha: sha, message: "Delete \(item.name)")
                dismiss()
            } catch {
                self.error = error.localizedDescription
                flash(error.localizedDescription)
            }
        }
    }

    private func shareFile() {
        guard let data else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(item.name)
            try data.write(to: url)
            share = SharedFile(url: url)
        } catch {
            flash(error.localizedDescription)
        }
    }

    private func flash(_ note: String) {
        savedNote = note
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { if savedNote == note { savedNote = nil } }
    }
}

struct NewFileView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let repo: Repo
    let branch: String
    let folder: String
    let onCreated: () -> Void
    @State private var name = ""
    @State private var content = ""
    @State private var showCommit = false

    init(repo: Repo, branch: String, folder: String, onCreated: @escaping () -> Void) {
        self.repo = repo
        self.branch = branch
        self.folder = folder
        self.onCreated = onCreated
    }

    private var fullPath: String {
        let n = name.trimmed
        return folder.isEmpty ? n : folder + "/" + n
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TextField("File name (folders allowed, e.g. src/main.swift)", text: $name)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                    .padding(12)
                Divider()
                CodeTextView(text: $content, editable: true)
            }
            .navigationTitle(folder.isEmpty ? "New file" : "New file in \(folder)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Commit") { showCommit = true }.disabled(name.trimmed.isEmpty)
                }
            }
            .sheet(isPresented: $showCommit) {
                CommitSheet(title: "Create file", branch: branch, defaultMessage: "Add \(name.trimmed)") { msg in
                    guard let api = state.api else { return }
                    try await api.putFile(repo.fullName, path: fullPath, branch: branch,
                                          data: Data(content.utf8), sha: nil, message: msg)
                    onCreated()
                    dismiss()
                }
            }
        }
    }
}

// MARK: - Releases

struct ReleasesView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openURL) private var openURL
    let repo: Repo
    @State private var releases: [Release] = []
    @State private var loading = false
    @State private var error: String?
    @State private var busyKey: String?
    @State private var share: SharedFile?
    @State private var copied: String?
    @State private var showNew = false

    init(repo: Repo) { self.repo = repo }

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
            }
            if !loading && releases.isEmpty && error == nil {
                Text("No releases yet.").foregroundStyle(.secondary)
            }
            ForEach(releases) { rel in
                Section {
                    releaseRows(rel)
                } header: {
                    releaseHeader(rel)
                }
            }
        }
        .themedBackground()
        .overlay { if loading && releases.isEmpty { ProgressView() } }
        .navigationTitle("Releases")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: $share) { ShareSheet(url: $0.url) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showNew = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $showNew) {
            NewReleaseView(repo: repo) { Task { await load() } }.environmentObject(state)
        }
        .safeAreaInset(edge: .bottom) {
            if let copied {
                Label(copied, systemImage: "link").font(.footnote).padding(8)
                    .background(.thinMaterial, in: Capsule()).padding(.bottom, 8)
            }
        }
    }

    private var latestID: Int? { releases.first { !$0.draft && !$0.prerelease }?.id }

    @ViewBuilder private func releaseRows(_ rel: Release) -> some View {
        if let notes = rel.body?.trimmed, !notes.isEmpty {
            DisclosureGroup("Release notes") {
                Text(markdown(notes)).font(.footnote)
            }
        }
        ForEach(rel.assets) { asset in
            assetRow(asset)
        }
        if let zip = rel.zipballURL {
            sourceRow(rel, zipball: zip)
        }
    }

    @ViewBuilder private func assetRow(_ asset: Asset) -> some View {
        let detail = "\(sizeString(asset.size)) · \(asset.downloadCount) downloads"
        downloadRow(key: "a\(asset.id)", title: asset.name, icon: fileIcon(asset.name),
                           detail: detail, link: asset.browserDownloadURL) {
            guard let api = state.api else { throw GitHubError(status: 0, message: "Signed out") }
            return try await api.download(asset.url, accept: "application/octet-stream", fileName: asset.name)
        }
        if ["ipa", "tipa"].contains((asset.name as NSString).pathExtension.lowercased()) {
            Button { installInLiveContainer(asset) } label: {
                HStack {
                    Label("Install in LiveContainer", systemImage: "square.and.arrow.down.on.square")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if busyKey == "lc\(asset.id)" { ProgressView() }
                }
            }
            .disabled(busyKey != nil)
        }
    }

    /// Hands LiveContainer a link it can download by itself. It has no GitHub sign-in, so for a
    /// private repo we pass the short-lived signed link GitHub redirects to.
    private func installInLiveContainer(_ asset: Asset) {
        busyKey = "lc\(asset.id)"
        error = nil
        Task {
            defer { busyKey = nil }
            do {
                var link = asset.browserDownloadURL
                if repo.isPrivate {
                    guard let api = state.api else { throw GitHubError(status: 0, message: "Signed out") }
                    link = try await api.signedLink(asset.url)
                }
                var safe = CharacterSet.alphanumerics
                safe.insert(charactersIn: "-._~")
                guard let encoded = link.addingPercentEncoding(withAllowedCharacters: safe),
                      let url = URL(string: "livecontainer://install?url=" + encoded) else {
                    throw GitHubError(status: 0, message: "Bad download link")
                }
                openURL(url) { opened in
                    if !opened { error = "Couldn't open LiveContainer. Check that it's installed." }
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func sourceRow(_ rel: Release, zipball: String) -> some View {
        let link = "https://github.com/\(repo.fullName)/archive/refs/tags/\(rel.tagName).zip"
        let fileName = "\(repo.name)-\(rel.tagName).zip"
        return downloadRow(key: "z\(rel.id)", title: "Source code (zip)", icon: "doc.zipper",
                           detail: nil, link: link) {
            guard let api = state.api else { throw GitHubError(status: 0, message: "Signed out") }
            return try await api.download(zipball, accept: "application/vnd.github+json", fileName: fileName)
        }
    }

    private func releaseHeader(_ rel: Release) -> some View {
        let subtitle = [rel.tagName, date(rel.publishedAt)].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(rel.title).font(.headline).foregroundStyle(.primary)
                if rel.id == latestID { badge("Latest", .green) }
                if rel.prerelease { badge("Pre-release", .orange) }
                if rel.draft { badge("Draft", .gray) }
            }
            Text(subtitle).font(.caption)
        }
        .textCase(nil)
    }

    private func downloadRow(key: String, title: String, icon: String, detail: String?, link: String,
                             fetch: @escaping () async throws -> URL) -> some View {
        Button {
            busyKey = key
            error = nil
            Task {
                do { share = SharedFile(url: try await fetch()) } catch { self.error = error.localizedDescription }
                busyKey = nil
            }
        } label: {
            HStack {
                IconBadge(systemImage: icon, color: icon == "doc.zipper" ? Theme.purple : Theme.indigo, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary).lineLimit(1)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if busyKey == key { ProgressView() } else { Image(systemName: "arrow.down.circle.fill").font(.title3).foregroundStyle(Theme.gradient) }
            }
        }
        .disabled(busyKey != nil)
        .swipeActions {
            Button { copyLink(link) } label: { Label("Copy link", systemImage: "link") }.tint(.blue)
        }
        .contextMenu {
            Button { copyLink(link) } label: { Label("Copy download link", systemImage: "link") }
            if let url = URL(string: link) {
                Button { openURL(url) } label: { Label("Open in Safari", systemImage: "safari") }
            }
        }
    }

    private func copyLink(_ link: String) {
        UIPasteboard.general.string = link
        copied = "Link copied"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = nil }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.2), in: Capsule()).foregroundStyle(color)
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }

    private func date(_ iso: String?) -> String? {
        guard let iso, let d = ISO8601DateFormatter().date(from: iso) else { return nil }
        return d.formatted(date: .abbreviated, time: .omitted)
    }

    private func load() async {
        guard let api = state.api else { return }
        loading = true
        defer { loading = false }
        do {
            releases = try await api.releases(repo.fullName)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
