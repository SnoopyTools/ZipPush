import Foundation

enum PushMode { case replace, merge }

enum PushError: LocalizedError {
    case emptyRepo, noFiles, noBase, noChanges, fileTooLarge(String), badReply(String)
    var errorDescription: String? {
        switch self {
        case .emptyRepo: return "Repository is empty."
        case .noFiles: return "The zip has no files to push."
        case .noBase: return "Couldn't find a branch to build on."
        case .noChanges: return "Nothing changed — the repo already matches the zip."
        case .fileTooLarge(let p): return "\(p) is over GitHub's 100 MB file limit."
        case .badReply(let what): return "Unexpected reply from GitHub (\(what))."
        }
    }
}

/// Pushes files as a single commit using GitHub's Git Data API (no git needed on device).
struct Pusher {
    let api: GitHubAPI
    let repo: String // "owner/name"

    static func escape(_ p: String) -> String {
        p.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? p
    }

    /// SHA of the branch head, nil if the branch doesn't exist. Throws .emptyRepo for a repo with no commits.
    func head(_ branch: String) async throws -> String? {
        let (data, http) = try await api.raw("GET", "/repos/\(repo)/git/ref/heads/\(Self.escape(branch))")
        switch http.statusCode {
        case 200:
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            return (obj?["object"] as? [String: Any])?["sha"] as? String
        case 404: return nil
        case 409: throw PushError.emptyRepo
        default: throw api.error(data, http)
        }
    }

    func repoHasCommits(defaultBranch: String) async throws -> Bool {
        do { _ = try await head(defaultBranch); return true } catch PushError.emptyRepo { return false }
    }

    func push(files: [LocalFile], branch: String, defaultBranch: String, mode: PushMode, message: String,
              progress: @escaping @MainActor (Double, String) -> Void) async throws -> URL {
        guard !files.isEmpty else { throw PushError.noFiles }
        if let big = files.first(where: { $0.size > 95_000_000 }) { throw PushError.fileTooLarge(big.path) }

        await progress(0, "Checking \(branch)…")
        var parent: String?
        var branchExists = true
        var bootstrapped = false
        do {
            parent = try await head(branch)
        } catch PushError.emptyRepo {
            // The Git Data API refuses empty repos, so create the first commit with one small file.
            await progress(0, "Empty repo — creating first commit…")
            let first = files.filter { $0.mode != "120000" }.min { $0.size < $1.size } ?? files[0]
            let data = try Data(contentsOf: first.url)
            try await api.json("PUT", "/repos/\(repo)/contents/\(Self.escape(first.path))",
                               ["message": message, "content": data.base64EncodedString(), "branch": branch])
            bootstrapped = true
            parent = try await head(branch)
        }
        if parent == nil {
            branchExists = false
            parent = try await head(defaultBranch)
        }
        guard let parentSHA = parent else { throw PushError.noBase }

        let parentCommit = try await api.json("GET", "/repos/\(repo)/git/commits/\(parentSHA)")
        let baseTree = (parentCommit["tree"] as? [String: Any])?["sha"] as? String

        // Upload blobs, 4 at a time.
        var shas: [String: String] = [:]
        var done = 0
        let total = files.count
        try await withThrowingTaskGroup(of: (String, String).self) { group in
            var next = 0
            while next < min(4, total) {
                let f = files[next]; next += 1
                group.addTask { (f.path, try await self.blob(f)) }
            }
            while let pair = try await group.next() {
                shas[pair.0] = pair.1
                done += 1
                await progress(Double(done) / Double(total) * 0.9, "Uploading \(done) of \(total)")
                if next < total {
                    let f = files[next]; next += 1
                    group.addTask { (f.path, try await self.blob(f)) }
                }
            }
        }

        await progress(0.92, "Building tree…")
        var treeBody: [String: Any] = ["tree": files.map {
            ["path": $0.path, "mode": $0.mode, "type": "blob", "sha": shas[$0.path] ?? ""]
        }]
        if mode == .merge, let baseTree { treeBody["base_tree"] = baseTree }
        let tree = try await api.json("POST", "/repos/\(repo)/git/trees", treeBody)
        guard let treeSHA = tree["sha"] as? String else { throw PushError.badReply("tree") }
        if branchExists && treeSHA == baseTree {
            // A one-file zip into an empty repo is already fully pushed by the first commit.
            if bootstrapped { return URL(string: "https://github.com/\(repo)/commit/\(parentSHA)")! }
            throw PushError.noChanges
        }

        await progress(0.96, "Committing…")
        let commit = try await api.json("POST", "/repos/\(repo)/git/commits",
                                        ["message": message, "tree": treeSHA, "parents": [parentSHA]])
        guard let commitSHA = commit["sha"] as? String else { throw PushError.badReply("commit") }

        if branchExists {
            try await api.json("PATCH", "/repos/\(repo)/git/refs/heads/\(Self.escape(branch))",
                               ["sha": commitSHA, "force": false])
        } else {
            try await api.json("POST", "/repos/\(repo)/git/refs",
                               ["ref": "refs/heads/\(branch)", "sha": commitSHA])
        }
        await progress(1, "Done")
        return URL(string: "https://github.com/\(repo)/commit/\(commitSHA)")!
    }

    private func blob(_ f: LocalFile) async throws -> String {
        let data: Data
        if f.mode == "120000" {
            data = Data(try FileManager.default.destinationOfSymbolicLink(atPath: f.url.path).utf8)
        } else {
            data = try Data(contentsOf: f.url)
        }
        let r = try await api.json("POST", "/repos/\(repo)/git/blobs",
                                   ["content": data.base64EncodedString(), "encoding": "base64"])
        guard let sha = r["sha"] as? String else { throw PushError.badReply("blob for \(f.path)") }
        return sha
    }
}
