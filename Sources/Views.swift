import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
struct GitXploreApp: App {
    @StateObject private var state = AppState()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                .tint(Theme.indigo)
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
    @State private var showAbout = false

    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    AppLogo(size: 96)
                    Text("GitXplore").font(.largeTitle.bold())
                    Text("Browse, edit and push to your GitHub repos")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            Section {
                SecureField("ghp_… or github_pat_…", text: $tokenText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
            } header: {
                Text("Personal access token")
            } footer: {
                Text("Make one at github.com/settings/tokens. Classic token: tick repo and workflow (and delete_repo to delete repos). Fine-grained: Contents, Workflows and Administration (read & write). Add user (classic) or Plan: read (fine-grained) to see Actions usage.")
            }
            Section {
                GradientRowButton("Sign in with token", systemImage: "key.fill") { signInWithToken() }
                    .disabled(tokenText.trimmed.isEmpty || busy)
            }

            Section {
                if let device {
                    VStack(spacing: 12) {
                        Text("Enter this code on GitHub").font(.subheadline).foregroundStyle(.secondary)
                        Text(device.userCode)
                            .font(.system(size: 34, weight: .bold, design: .monospaced))
                            .foregroundStyle(Theme.gradient)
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
                    Button { startDeviceFlow() } label: {
                        IconLabel("Sign in with GitHub code", systemImage: "person.badge.key.fill", color: .black)
                    }
                    .disabled(clientID.trimmed.isEmpty || busy)
                }
            } header: {
                Text("Or sign in with a code")
            } footer: {
                Text("Needs an OAuth App: github.com/settings/developers → New OAuth App (any URLs) → tick “Enable Device Flow” → paste its Client ID.")
            }

            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }

            Section { VersionFooter() }
        }
        .themedBackground()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showAbout = true } label: { Image(systemName: "info.circle") }
            }
        }
        .sheet(isPresented: $showAbout) { AboutView() }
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
    @State private var showAbout = false
    @State private var path: [Repo] = []
    @State private var askDelete: Repo?
    @State private var confirmDelete: Repo?
    @State private var deleting: Repo?
    @State private var askVisibility: Repo?
    @State private var renaming: Repo?
    @State private var changingVisibility: Repo?
    @State private var showAccount = false

    private var filtered: [Repo] {
        search.isEmpty ? repos : repos.filter { $0.fullName.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let user = state.user, search.isEmpty {
                    Section { userCard(user) }
                }
                if let warn = state.scopeWarning {
                    Label(warn, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                if let zip = state.pendingZip {
                    IconLabel("\(zip.lastPathComponent) is ready — pick a repo", systemImage: "doc.zipper", color: Theme.purple)
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
                Section {
                    ForEach(filtered) { repo in repoItem(repo) }
                } header: {
                    if !repos.isEmpty { Text(search.isEmpty ? "\(repos.count) repositories" : "\(filtered.count) matches") }
                }
                if !repos.isEmpty { Section { VersionFooter() } }
            }
            .themedBackground()
            .overlay { if loading && repos.isEmpty { ProgressView() } }
            .searchable(text: $search, prompt: "Search repos")
            .refreshable { await load() }
            .navigationTitle("GitXplore")
            .navigationDestination(for: Repo.self) { RepoView(repo: $0, onRename: replace) }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showNew = true } label: { Image(systemName: "plus.circle.fill").font(.title3) }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        if let login = state.user?.login { Text("Signed in as \(login)") }
                        Button { showAccount = true } label: { Label("Account, token & Actions usage", systemImage: "person.crop.circle") }
                        Button { showAbout = true } label: { Label("About GitXplore", systemImage: "info.circle") }
                        Button(role: .destructive) { state.signOut() } label: {
                            Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } label: {
                        avatar(size: 30)
                    }
                }
            }
            .sheet(isPresented: $showNew) {
                NewRepoView { repo in
                    repos.insert(repo, at: 0)
                    path = [repo]
                }
            }
            .sheet(isPresented: $showAbout) { AboutView() }
            .sheet(isPresented: $showAccount) { AccountView(repos: repos).environmentObject(state) }
            .sheet(item: $renaming) { RenameRepoSheet(repo: $0, onRename: replace).environmentObject(state) }
            .alert(visibilityTitle, isPresented: visibilityShown,
                   presenting: askVisibility) { repo in
                Button(repo.isPrivate ? "Make public" : "Make private", role: repo.isPrivate ? .destructive : nil) {
                    setVisibility(repo, isPrivate: !repo.isPrivate)
                }
                Button("Cancel", role: .cancel) {}
            } message: { repo in
                Text(repo.isPrivate
                     ? "Anyone on the internet will be able to see \(repo.fullName), including its code, history and releases."
                     : "Only you and collaborators will see \(repo.fullName). Stars and watchers from other people are removed, and Actions minutes start counting against your allowance.")
            }
            // Delete step 1: do you want to delete it?
            .confirmationDialog("Delete \(askDelete?.name ?? "")?", isPresented: Binding(
                get: { askDelete != nil }, set: { if !$0 { askDelete = nil } }),
                titleVisibility: .visible, presenting: askDelete) { repo in
                Button("Delete repository", role: .destructive) {
                    askDelete = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { confirmDelete = repo }
                }
                Button("Cancel", role: .cancel) { askDelete = nil }
            } message: { repo in
                Text(repo.fullName)
            }
            // Delete step 2: are you sure?
            .alert("Are you sure?", isPresented: Binding(
                get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                presenting: confirmDelete) { repo in
                Button("Delete permanently", role: .destructive) { delete(repo) }
                Button("Cancel", role: .cancel) {}
            } message: { repo in
                Text("\(repo.fullName) will be permanently deleted from GitHub, including its code, issues and releases. This can't be undone.")
            }
            .task { if repos.isEmpty { await load() } }
        }
    }

    private var visibilityTitle: String {
        guard let r = askVisibility else { return "" }
        return r.isPrivate ? "Make \(r.name) public?" : "Make \(r.name) private?"
    }

    private var visibilityShown: Binding<Bool> {
        Binding(get: { askVisibility != nil }, set: { if !$0 { askVisibility = nil } })
    }

    private func repoItem(_ repo: Repo) -> some View {
                NavigationLink(value: repo) { repoRow(repo) }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button { askVisibility = repo } label: {
                            Label(repo.isPrivate ? "Make public" : "Make private",
                                  systemImage: repo.isPrivate ? "lock.open.fill" : "lock.fill")
                        }
                        .tint(repo.isPrivate ? Theme.indigo : .orange)
                        Button { renaming = repo } label: { Label("Rename", systemImage: "pencil") }
                            .tint(.blue)
                    }
                    .contextMenu {
                        Button { renaming = repo } label: { Label("Rename", systemImage: "pencil") }
                        Button { askVisibility = repo } label: {
                            Label(repo.isPrivate ? "Make public" : "Make private",
                                  systemImage: repo.isPrivate ? "lock.open" : "lock")
                        }
                        Button { UIPasteboard.general.string = repo.fullName } label: {
                            Label("Copy name", systemImage: "doc.on.doc")
                        }
                        Button(role: .destructive) { askDelete = repo } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { askDelete = repo } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .disabled(deleting?.id == repo.id || changingVisibility?.id == repo.id)
                    .opacity(deleting?.id == repo.id || changingVisibility?.id == repo.id ? 0.4 : 1)
    }

    private func avatar(size: CGFloat) -> some View {
        AsyncImage(url: state.user?.avatarURL) { img in
            img.resizable().scaledToFill()
        } placeholder: {
            Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(Theme.gradient)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private func userCard(_ user: GHUser) -> some View {
        HStack(spacing: 14) {
            avatar(size: 54)
                .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 2))
            VStack(alignment: .leading, spacing: 2) {
                Text("Signed in as").font(.caption).opacity(0.85)
                Text(user.login).font(.title3.bold())
            }
            Spacer()
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.title2)
                .opacity(0.8)
        }
        .foregroundStyle(.white)
        .padding(16)
        .background(Theme.gradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
    }

    private func repoRow(_ repo: Repo) -> some View {
        HStack(spacing: 12) {
            IconBadge(systemImage: repo.isPrivate ? "lock.fill" : "book.closed.fill",
                      color: repo.isPrivate ? .orange : Theme.indigo, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(repo.name).font(.headline)
                Text(repo.description?.isEmpty == false ? repo.description! : repo.fullName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    private func replace(_ updated: Repo) {
        if let i = repos.firstIndex(where: { $0.id == updated.id }) {
            withAnimation { repos[i] = updated }
        }
        error = nil
    }

    private func delete(_ repo: Repo) {
        guard let api = state.api else { return }
        deleting = repo
        Task {
            do {
                try await api.deleteRepo(repo.fullName)
                withAnimation { repos.removeAll { $0.id == repo.id } }
                error = nil
            } catch let e as GitHubError where e.status == 403 || e.status == 404 {
                error = "Couldn't delete \(repo.fullName): \(e.message). Deleting needs a token with the delete_repo scope "
                    + "(or a fine-grained token with Administration: write). Sign out and sign in again with one."
            } catch {
                self.error = "Couldn't delete \(repo.fullName): \(error.localizedDescription)"
            }
            deleting = nil
        }
    }

    private func setVisibility(_ repo: Repo, isPrivate: Bool) {
        guard let api = state.api else { return }
        changingVisibility = repo
        Task {
            do {
                let updated = try await api.setVisibility(repo.fullName, isPrivate: isPrivate)
                if let i = repos.firstIndex(where: { $0.id == repo.id }) {
                    withAnimation { repos[i] = updated }
                }
                error = nil
            } catch let e as GitHubError where e.status == 403 || e.status == 404 {
                error = "Couldn't change \(repo.fullName): \(e.message). This needs the repo scope "
                    + "(or a fine-grained token with Administration: write)."
            } catch {
                self.error = "Couldn't change \(repo.fullName): \(error.localizedDescription)"
            }
            changingVisibility = nil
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
            .themedBackground()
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
                        IconLabel(zip == nil ? "Choose zip…" : "Choose a different zip…", systemImage: "doc.zipper", color: Theme.purple)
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
                Label {
                    TextField("Branch", text: $branch)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } icon: { IconBadge(systemImage: "arrow.triangle.branch", color: .teal) }
                Label {
                    TextField("Message", text: $message)
                } icon: { IconBadge(systemImage: "text.bubble.fill", color: .blue) }
            }
            .disabled(pushing)

            Section {
                if pushing {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: progress).tint(Theme.purple)
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    GradientRowButton("Push to \(repo.name)", systemImage: "arrow.up.circle.fill") {
                        Task { await prepareToPush() }
                    }
                    .disabled(files.isEmpty || branch.trimmed.isEmpty || loadingZip)
                }
            }

            if let resultURL {
                Section {
                    Label("Pushed!", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.headline)
                    Button { openURL(resultURL) } label: { IconLabel("View commit", systemImage: "checkmark.seal.fill", color: .green) }
                    Button { openURL(repo.htmlURL) } label: { IconLabel("Open repo", systemImage: "safari.fill", color: .blue) }
                }
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .themedBackground()
        .navigationTitle(repo.name)
        .navigationBarTitleDisplayMode(.inline)
        .filePicker(isPresented: $showImporter, types: [.zip]) { urls in
            if let url = urls.first { load(url) }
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
        let msg = message.trimmed.isEmpty ? "Upload via GitXplore" : message.trimmed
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
