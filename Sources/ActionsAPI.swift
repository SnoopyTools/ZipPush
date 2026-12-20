import Foundation

// MARK: - Models

struct WorkflowRun: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String?
    let displayTitle: String?
    let runNumber: Int
    let runAttempt: Int?
    let event: String?
    let status: String?      // queued, in_progress, completed, waiting, requested, pending
    let conclusion: String?  // success, failure, cancelled, skipped, timed_out, action_required, neutral
    let headBranch: String?
    let headSha: String
    let createdAt: String?
    let updatedAt: String?
    let runStartedAt: String?
    let htmlURL: URL
    let workflowID: Int?
    enum CodingKeys: String, CodingKey {
        case id, name, event, status, conclusion
        case displayTitle = "display_title", runNumber = "run_number", runAttempt = "run_attempt"
        case headBranch = "head_branch", headSha = "head_sha", createdAt = "created_at"
        case updatedAt = "updated_at", runStartedAt = "run_started_at", htmlURL = "html_url"
        case workflowID = "workflow_id"
    }
    var isFinished: Bool { status == "completed" }
    var title: String { (displayTitle?.isEmpty == false ? displayTitle : nil) ?? name ?? "Run #\(runNumber)" }
}

struct WorkflowJob: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let status: String?
    let conclusion: String?
    let startedAt: String?
    let completedAt: String?
    let steps: [Step]?
    let htmlURL: URL?
    enum CodingKeys: String, CodingKey {
        case id, name, status, conclusion, steps
        case startedAt = "started_at", completedAt = "completed_at", htmlURL = "html_url"
    }
    struct Step: Decodable, Hashable {
        let name: String
        let status: String?
        let conclusion: String?
        let number: Int
    }
}

struct Artifact: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let sizeInBytes: Int
    let expired: Bool
    let createdAt: String?
    let expiresAt: String?
    let archiveDownloadURL: String
    let workflowRun: RunRef?
    enum CodingKeys: String, CodingKey {
        case id, name, expired
        case sizeInBytes = "size_in_bytes", createdAt = "created_at", expiresAt = "expires_at"
        case archiveDownloadURL = "archive_download_url", workflowRun = "workflow_run"
    }
    struct RunRef: Decodable, Hashable {
        let id: Int?
        let headBranch: String?
        let headSha: String?
        enum CodingKeys: String, CodingKey { case id, headBranch = "head_branch", headSha = "head_sha" }
    }
}

struct Workflow: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let path: String
    let state: String
}

// MARK: - Calls

extension GitHubAPI {
    func runs(_ repo: String, page: Int = 1) async throws -> [WorkflowRun] {
        struct Wrap: Decodable { let workflowRuns: [WorkflowRun]
            enum CodingKeys: String, CodingKey { case workflowRuns = "workflow_runs" } }
        return try await decoded(Wrap.self, "GET", "/repos/\(repo)/actions/runs?per_page=30&page=\(page)").workflowRuns
    }

    func run(_ repo: String, id: Int) async throws -> WorkflowRun {
        try await decoded(WorkflowRun.self, "GET", "/repos/\(repo)/actions/runs/\(id)")
    }

    func jobs(_ repo: String, runID: Int) async throws -> [WorkflowJob] {
        struct Wrap: Decodable { let jobs: [WorkflowJob] }
        return try await decoded(Wrap.self, "GET", "/repos/\(repo)/actions/runs/\(runID)/jobs?per_page=100").jobs
    }

    func artifacts(_ repo: String, runID: Int? = nil) async throws -> [Artifact] {
        struct Wrap: Decodable { let artifacts: [Artifact] }
        let path = runID.map { "/repos/\(repo)/actions/runs/\($0)/artifacts?per_page=100" }
            ?? "/repos/\(repo)/actions/artifacts?per_page=60"
        return try await decoded(Wrap.self, "GET", path).artifacts
    }

    func workflows(_ repo: String) async throws -> [Workflow] {
        struct Wrap: Decodable { let workflows: [Workflow] }
        return try await decoded(Wrap.self, "GET", "/repos/\(repo)/actions/workflows?per_page=100").workflows
    }

    /// Starts a workflow. Only works if the workflow has a `workflow_dispatch` trigger.
    func dispatch(_ repo: String, workflowID: Int, ref: String) async throws {
        try await json("POST", "/repos/\(repo)/actions/workflows/\(workflowID)/dispatches", ["ref": ref])
    }

    func rerun(_ repo: String, runID: Int, failedOnly: Bool) async throws {
        try await json("POST", "/repos/\(repo)/actions/runs/\(runID)/\(failedOnly ? "rerun-failed-jobs" : "rerun")")
    }

    func cancelRun(_ repo: String, runID: Int) async throws {
        try await json("POST", "/repos/\(repo)/actions/runs/\(runID)/cancel")
    }

    func deleteArtifact(_ repo: String, id: Int) async throws {
        try await json("DELETE", "/repos/\(repo)/actions/artifacts/\(id)")
    }

    /// A job's plain-text log, with GitHub's timestamp prefix removed from each line.
    func jobLog(_ repo: String, jobID: Int) async throws -> String {
        let file = try await download("/repos/\(repo)/actions/jobs/\(jobID)/logs", accept: "application/vnd.github+json",
                                      fileName: "job-\(jobID).log")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let data = try Data(contentsOf: file)
        let text = String(decoding: data, as: UTF8.self)
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
            // "2024-05-01T12:34:56.1234567Z message"
            if line.count > 29, line.dropFirst(4).first == "-", let space = line.firstIndex(of: " "),
               line.distance(from: line.startIndex, to: space) <= 30 {
                return line[line.index(after: space)...]
            }
            return line
        }.joined(separator: "\n")
    }

    /// Downloads an artifact and unpacks it. Returns the folder holding its files.
    func downloadArtifact(_ artifact: Artifact) async throws -> URL {
        let zip = try await download(artifact.archiveDownloadURL, accept: "application/vnd.github+json",
                                     fileName: "\(artifact.name).zip")
        return try await Task.detached {
            let extracted = try ZipPrep.extract(zip)
            return extracted.extractedDir
        }.value
    }

    /// The zip of an artifact, as GitHub serves it.
    func downloadArtifactZip(_ artifact: Artifact) async throws -> URL {
        try await download(artifact.archiveDownloadURL, accept: "application/vnd.github+json",
                           fileName: "\(artifact.name).zip")
    }
}

// MARK: - Publishing releases

struct ReleaseDraft {
    var tag: String
    var name: String
    var notes: String
    var target: String  // branch or commit SHA the tag points at (if the tag is new)
    var prerelease: Bool
    var makeLatest: Bool
}

private final class UploadProgress: NSObject, URLSessionTaskDelegate {
    let onProgress: @Sendable (Double) -> Void
    init(_ onProgress: @escaping @Sendable (Double) -> Void) { self.onProgress = onProgress }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        onProgress(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
    }
}

extension GitHubAPI {
    func release(_ repo: String, tag: String) async throws -> Release? {
        let (data, http) = try await raw("GET", "/repos/\(repo)/releases/tags/\(tag.pathEscaped)")
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else { throw error(data, http) }
        return try JSONDecoder().decode(Release.self, from: data)
    }

    func createRelease(_ repo: String, _ d: ReleaseDraft) async throws -> Release {
        var body: [String: Any] = [
            "tag_name": d.tag,
            "name": d.name.isEmpty ? d.tag : d.name,
            "body": d.notes,
            "prerelease": d.prerelease,
            "make_latest": d.makeLatest ? "true" : "false",
        ]
        if !d.target.isEmpty { body["target_commitish"] = d.target }
        return try await decoded(Release.self, "POST", "/repos/\(repo)/releases", body)
    }

    func deleteAsset(_ repo: String, id: Int) async throws {
        try await json("DELETE", "/repos/\(repo)/releases/assets/\(id)")
    }

    /// Uploads one file to a release. Replaces an asset with the same name.
    func uploadAsset(_ repo: String, release: Release, file: URL, name: String,
                     onProgress: @escaping @Sendable (Double) -> Void) async throws {
        if let old = release.assets.first(where: { $0.name == name }) {
            try await deleteAsset(repo, id: old.id)
        }
        var comps = URLComponents(string: "https://uploads.github.com/repos/\(repo)/releases/\(release.id)/assets")!
        comps.queryItems = [URLQueryItem(name: "name", value: name)]
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.timeoutInterval = 1800
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("GitXplore", forHTTPHeaderField: "User-Agent")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (data, resp) = try await URLSession.shared.upload(for: req, fromFile: file, delegate: UploadProgress(onProgress))
        guard let http = resp as? HTTPURLResponse else { throw GitHubError(status: 0, message: "No response") }
        guard (200..<300).contains(http.statusCode) else { throw error(data, http) }
    }
}
