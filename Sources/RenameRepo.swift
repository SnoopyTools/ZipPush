import SwiftUI

extension GitHubAPI {
    /// Renames a repo. Needs repo scope (or Administration: write) and admin access to the repo.
    func renameRepo(_ fullName: String, to name: String) async throws -> Repo {
        try await decoded(Repo.self, "PATCH", "/repos/\(fullName)", ["name": name])
    }
}

enum RepoName {
    /// GitHub only allows letters, digits, ".", "-" and "_"; anything else becomes a dash.
    static func cleaned(_ text: String) -> String {
        text.trimmed.replacingOccurrences(of: "[^A-Za-z0-9._-]+", with: "-", options: .regularExpression)
    }

    static func isValid(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 100 && name != "." && name != ".."
    }
}

struct RenameRepoSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let repo: Repo
    let onRename: (Repo) -> Void
    @State private var text: String
    @State private var busy = false
    @State private var error: String?

    init(repo: Repo, onRename: @escaping (Repo) -> Void) {
        self.repo = repo
        self.onRename = onRename
        _text = State(initialValue: repo.name)
    }

    private var newName: String { RepoName.cleaned(text) }
    private var canRename: Bool { RepoName.isValid(newName) && newName != repo.name }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Repository name", text: $text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .disabled(busy)
                    if canRename && newName != text.trimmed {
                        Text("Will be saved as \(newName)").font(.footnote).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Old links to \(repo.fullName) redirect to the new name, unless you later create another repo with the old name. This doesn't change the name of the app inside the repo.")
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .themedBackground()
            .navigationTitle("Rename repo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Rename") { rename() }.disabled(!canRename)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(busy)
    }

    private func rename() {
        guard let api = state.api, canRename else { return }
        let name = newName
        busy = true
        error = nil
        Task {
            do {
                let updated = try await api.renameRepo(repo.fullName, to: name)
                onRename(updated)
                dismiss()
            } catch let e as GitHubError where e.status == 403 || e.status == 404 {
                error = "Couldn't rename: \(e.message). This needs admin access to the repo and a token with the repo scope "
                    + "(or a fine-grained token with Administration: write)."
            } catch let e as GitHubError where e.status == 422 {
                error = "GitHub wouldn't accept \(name): \(e.message)"
            } catch {
                self.error = "Couldn't rename: \(error.localizedDescription)"
            }
            busy = false
        }
    }
}
