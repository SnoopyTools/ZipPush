import Foundation

struct ContentItem: Decodable, Identifiable, Hashable {
    let name: String
    let path: String
    let sha: String
    let type: String // file, dir, symlink, submodule
    let size: Int
    var id: String { path }
}

struct Release: Decodable, Identifiable {
    let id: Int
    let name: String?
    let tagName: String
    let body: String?
    let publishedAt: String?
    let prerelease: Bool
    let draft: Bool
    let htmlURL: URL
    let zipballURL: String?
    let assets: [Asset]
    enum CodingKeys: String, CodingKey {
        case id, name, body, prerelease, draft, assets
        case tagName = "tag_name", publishedAt = "published_at", htmlURL = "html_url", zipballURL = "zipball_url"
    }
    var title: String { (name?.isEmpty == false ? name : nil) ?? tagName }
}

struct Asset: Decodable, Identifiable {
    let id: Int
    let name: String
    let size: Int
    let downloadCount: Int
    let browserDownloadURL: String
    let url: String
    enum CodingKeys: String, CodingKey {
        case id, name, size, url
        case downloadCount = "download_count", browserDownloadURL = "browser_download_url"
    }
}

private struct Branch: Decodable { let name: String }

/// Drops the GitHub token when a download redirects to another host (S3, codeload), which would otherwise reject it.
private final class AuthStripper: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        var r = request
        if let host = r.url?.host, host != "api.github.com", host != "github.com" {
            r.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return r
    }
}

extension GitHubAPI {
    func branches(_ repo: String) async throws -> [String] {
        try await decoded([Branch].self, "GET", "/repos/\(repo)/branches?per_page=100").map(\.name)
    }

    func contents(_ repo: String, path: String, ref: String) async throws -> [ContentItem] {
        let p = path.isEmpty ? "" : "/" + path.pathEscaped
        let (data, http) = try await raw("GET", "/repos/\(repo)/contents\(p)?ref=\(ref.queryEscaped)")
        guard (200..<300).contains(http.statusCode) else {
            let err = error(data, http)
            if http.statusCode == 404, err.message.lowercased().contains("empty") {
                throw GitHubError(status: 0, message: "This repository is empty. Tap + to add a file, or push a zip.")
            }
            throw err
        }
        let items = try JSONDecoder().decode([ContentItem].self, from: data)
        return items.sorted {
            if ($0.type == "dir") != ($1.type == "dir") { return $0.type == "dir" }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func fileData(_ repo: String, path: String, ref: String) async throws -> Data {
        let (data, http) = try await raw("GET", "/repos/\(repo)/contents/\(path.pathEscaped)?ref=\(ref.queryEscaped)",
                                         accept: "application/vnd.github.raw+json")
        guard (200..<300).contains(http.statusCode) else { throw error(data, http) }
        return data
    }

    /// Creates or updates one file as a commit. Returns the file's new blob SHA.
    @discardableResult
    func putFile(_ repo: String, path: String, branch: String, data: Data, sha: String?, message: String) async throws -> String {
        var body: [String: Any] = ["message": message, "content": data.base64EncodedString(), "branch": branch]
        if let sha { body["sha"] = sha }
        let r = try await json("PUT", "/repos/\(repo)/contents/\(path.pathEscaped)", body)
        return (r["content"] as? [String: Any])?["sha"] as? String ?? ""
    }

    func deleteFile(_ repo: String, path: String, branch: String, sha: String, message: String) async throws {
        try await json("DELETE", "/repos/\(repo)/contents/\(path.pathEscaped)",
                       ["message": message, "sha": sha, "branch": branch])
    }

    func releases(_ repo: String) async throws -> [Release] {
        let list = try await decoded([Release].self, "GET", "/repos/\(repo)/releases?per_page=50")
        // GitHub orders releases by tag name as text (build-9 before build-14),
        // so sort newest first by publish date. Drafts have no date: keep them on top.
        if !list.isEmpty { return list.sorted { ($0.publishedAt ?? "~") > ($1.publishedAt ?? "~") } }
        // GitHub's release list can lag behind for new repos and come back empty
        // even though releases exist. Fall back to looking each tag up directly.
        return await releasesFromTags(repo)
    }

    private struct TagName: Decodable { let name: String }

    private func releasesFromTags(_ repo: String) async -> [Release] {
        guard let tags = try? await decoded([TagName].self, "GET", "/repos/\(repo)/tags?per_page=30"), !tags.isEmpty else {
            return []
        }
        var found: [Release] = []
        await withTaskGroup(of: Release?.self) { group in
            for tag in tags {
                group.addTask {
                    let path = "/repos/\(repo)/releases/tags/\(tag.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tag.name)"
                    return try? await self.decoded(Release.self, "GET", path)
                }
            }
            for await r in group { if let r { found.append(r) } }
        }
        // Newest first, like GitHub's own list.
        return found.sorted { ($0.publishedAt ?? "") > ($1.publishedAt ?? "") }
    }

    /// The temporary, sign-in-free address GitHub redirects an asset download to.
    func signedLink(_ assetURL: String) async throws -> String {
        guard let url = URL(string: assetURL) else { throw GitHubError(status: 0, message: "Bad download link") }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        req.setValue("GitXplore", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req, delegate: NoRedirect())
        guard let http = resp as? HTTPURLResponse else { throw GitHubError(status: 0, message: "No response") }
        guard let location = http.value(forHTTPHeaderField: "Location") else { throw error(data, http) }
        return location
    }

    /// Downloads to a temp file with the given name and returns its URL.
    func download(_ urlString: String, accept: String, fileName: String) async throws -> URL {
        guard let url = URL(string: urlString.hasPrefix("http") ? urlString : "https://api.github.com" + urlString) else {
            throw GitHubError(status: 0, message: "Bad download link")
        }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 600
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(accept, forHTTPHeaderField: "Accept")
        req.setValue("GitXplore", forHTTPHeaderField: "User-Agent")
        let (tmp, resp) = try await URLSession.shared.download(for: req, delegate: AuthStripper())
        guard let http = resp as? HTTPURLResponse else { throw GitHubError(status: 0, message: "No response") }
        guard (200..<300).contains(http.statusCode) else {
            throw error((try? Data(contentsOf: tmp)) ?? Data(), http)
        }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(fileName.replacingOccurrences(of: "/", with: "-"))
        try fm.moveItem(at: tmp, to: dest)
        return dest
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
