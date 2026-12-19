import Foundation

struct GitHubError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { status > 0 ? "GitHub \(status): \(message)" : message }
}

struct GHUser: Decodable {
    let login: String
    let avatarURL: URL?
    enum CodingKeys: String, CodingKey { case login, avatarURL = "avatar_url" }
}

struct Repo: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let fullName: String
    let isPrivate: Bool
    let defaultBranch: String?
    let description: String?
    let htmlURL: URL
    enum CodingKeys: String, CodingKey {
        case id, name, description
        case fullName = "full_name"
        case isPrivate = "private"
        case defaultBranch = "default_branch"
        case htmlURL = "html_url"
    }
}

final class GitHubAPI: @unchecked Sendable {
    let token: String
    init(token: String) { self.token = token }

    func raw(_ method: String, _ path: String, json: Any? = nil,
             accept: String = "application/vnd.github+json") async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: "https://api.github.com" + path) else {
            throw GitHubError(status: 0, message: "Bad URL: \(path)")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 180
        req.cachePolicy = .reloadIgnoringLocalCacheData // GitHub sends max-age=60; never show stale files after a commit
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(accept, forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("GitXplore", forHTTPHeaderField: "User-Agent")
        if let json {
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var attempt = 0
        while true {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw GitHubError(status: 0, message: "No response") }
            if http.statusCode == 403 || http.statusCode == 429, attempt < 4, isRateLimited(http, data) {
                attempt += 1
                let wait = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? Double(5 * attempt)
                try await Task.sleep(nanoseconds: UInt64(min(wait, 60) * 1_000_000_000))
                continue
            }
            return (data, http)
        }
    }

    private func isRateLimited(_ http: HTTPURLResponse, _ data: Data) -> Bool {
        if http.value(forHTTPHeaderField: "Retry-After") != nil { return true }
        let text = String(data: data, encoding: .utf8)?.lowercased() ?? ""
        return text.contains("rate limit")
    }

    func error(_ data: Data, _ http: HTTPURLResponse) -> GitHubError {
        var msg = HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let m = obj["message"] as? String { msg = m }
            if let errs = obj["errors"] as? [[String: Any]] {
                let details = errs.compactMap { ($0["message"] as? String) ?? ($0["code"] as? String) }
                if !details.isEmpty { msg += " (" + details.joined(separator: ", ") + ")" }
            }
        }
        if http.statusCode == 404 && msg == "Not Found" {
            msg = "Not Found — check the token has access to this repo"
        }
        return GitHubError(status: http.statusCode, message: msg)
    }

    @discardableResult
    func json(_ method: String, _ path: String, _ body: Any? = nil) async throws -> [String: Any] {
        let (data, http) = try await raw(method, path, json: body)
        guard (200..<300).contains(http.statusCode) else { throw error(data, http) }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    func decoded<T: Decodable>(_ type: T.Type, _ method: String, _ path: String, _ body: Any? = nil) async throws -> T {
        let (data, http) = try await raw(method, path, json: body)
        guard (200..<300).contains(http.statusCode) else { throw error(data, http) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Returns the user and the token's scopes (classic tokens only; nil for fine-grained).
    func user() async throws -> (GHUser, String?) {
        let (data, http) = try await raw("GET", "/user")
        guard (200..<300).contains(http.statusCode) else { throw error(data, http) }
        return (try JSONDecoder().decode(GHUser.self, from: data), http.value(forHTTPHeaderField: "X-OAuth-Scopes"))
    }

    func repos() async throws -> [Repo] {
        var all: [Repo] = []
        for page in 1...30 {
            let batch = try await decoded([Repo].self, "GET",
                "/user/repos?per_page=100&page=\(page)&sort=pushed&affiliation=owner,collaborator,organization_member")
            all += batch
            if batch.count < 100 { break }
        }
        return all
    }

    /// Permanently deletes a repo. Needs the delete_repo scope.
    func deleteRepo(_ fullName: String) async throws {
        try await json("DELETE", "/repos/\(fullName)")
    }

    /// Makes a repo public or private. Needs repo scope (or Administration: write).
    func setVisibility(_ fullName: String, isPrivate: Bool) async throws -> Repo {
        try await decoded(Repo.self, "PATCH", "/repos/\(fullName)", ["private": isPrivate])
    }

    /// This month's metered usage from GitHub's billing platform.
    /// Classic tokens need the `user` scope; fine-grained need the "Plan" (read) account permission.
    func billingUsage(login: String, year: Int, month: Int) async throws -> [UsageItem] {
        let (data, http) = try await raw("GET", "/users/\(login.pathEscaped)/settings/billing/usage?year=\(year)&month=\(month)")
        guard (200..<300).contains(http.statusCode) else { throw error(data, http) }
        struct Wrap: Decodable { let usageItems: [UsageItem]? }
        return (try JSONDecoder().decode(Wrap.self, from: data)).usageItems ?? []
    }

    func createRepo(name: String, description: String, isPrivate: Bool) async throws -> Repo {
        var body: [String: Any] = ["name": name, "private": isPrivate, "auto_init": false]
        if !description.isEmpty { body["description"] = description }
        return try await decoded(Repo.self, "POST", "/user/repos", body)
    }
}

struct UsageItem: Decodable {
    let product: String?
    let sku: String?
    let unitType: String?
    let quantity: Double?
    let grossQuantity: Double?
    let pricePerUnit: Double?
    let grossAmount: Double?
    let discountAmount: Double?
    let netAmount: Double?
    let repositoryName: String?

    var minutes: Double { quantity ?? grossQuantity ?? 0 }
    var isActionsMinutes: Bool {
        (product ?? "").lowercased() == "actions" && (unitType ?? "").lowercased() == "minutes"
    }
    /// How many free-allowance minutes one real minute uses up on this runner type.
    var multiplier: Double {
        let s = (sku ?? "").lowercased()
        if s.contains("macos") { return 10 }
        if s.contains("windows") { return 2 }
        return 1
    }
    var runnerName: String {
        let s = (sku ?? "").lowercased()
        if s.contains("macos") { return "macOS" }
        if s.contains("windows") { return "Windows" }
        if s.contains("linux") { return "Linux" }
        return sku ?? "Other"
    }
}

// MARK: - Device flow login

struct DeviceCode {
    let deviceCode: String
    let userCode: String
    let verificationURI: URL
    let interval: Int
    let expiresAt: Date
}

enum DeviceFlow {
    private static func post(_ url: String, _ params: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: url)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var comps = URLComponents()
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        req.httpBody = comps.percentEncodedQuery?.data(using: .utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw GitHubError(status: http.statusCode,
                              message: obj["error_description"] as? String ?? obj["error"] as? String ?? "Request failed")
        }
        return obj
    }

    static func start(clientID: String) async throws -> DeviceCode {
        let o = try await post("https://github.com/login/device/code", ["client_id": clientID, "scope": "repo workflow delete_repo user"])
        if let err = o["error"] as? String {
            throw GitHubError(status: 0, message: o["error_description"] as? String ?? err)
        }
        guard let dc = o["device_code"] as? String,
              let uc = o["user_code"] as? String,
              let uri = (o["verification_uri"] as? String).flatMap(URL.init(string:)) else {
            throw GitHubError(status: 0, message: "Unexpected reply from GitHub — is Device Flow enabled on the OAuth App?")
        }
        return DeviceCode(deviceCode: dc, userCode: uc, verificationURI: uri,
                          interval: o["interval"] as? Int ?? 5,
                          expiresAt: Date().addingTimeInterval(Double(o["expires_in"] as? Int ?? 900)))
    }

    static func poll(clientID: String, code: DeviceCode) async throws -> String {
        var interval = code.interval
        while Date() < code.expiresAt {
            try await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
            let o = try await post("https://github.com/login/oauth/access_token", [
                "client_id": clientID,
                "device_code": code.deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ])
            if let token = o["access_token"] as? String { return token }
            switch o["error"] as? String {
            case "authorization_pending": continue
            case "slow_down": interval = (o["interval"] as? Int) ?? interval + 5
            case "access_denied": throw GitHubError(status: 0, message: "Sign-in was cancelled on GitHub.")
            case "expired_token": throw GitHubError(status: 0, message: "The code expired. Try again.")
            default: throw GitHubError(status: 0, message: o["error_description"] as? String ?? "Sign-in failed.")
            }
        }
        throw GitHubError(status: 0, message: "The code expired. Try again.")
    }
}
