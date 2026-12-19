import Foundation
import Security

/// Token storage: Keychain, falling back to a protected file if the Keychain is unavailable (e.g. some LiveContainer setups).
enum TokenStore {
    private static let service = "com.snoopytools.gitxplore"
    private static let account = "github-token"
    private static var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(".token")
    }

    static func save(_ token: String) {
        delete()
        var add = base
        add[kSecValueData as String] = Data(token.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        if SecItemAdd(add as CFDictionary, nil) != errSecSuccess {
            try? Data(token.utf8).write(to: fileURL, options: [.atomic, .completeFileProtection])
        }
    }

    static func load() -> String? {
        var q = base
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data {
            return String(data: d, encoding: .utf8)
        }
        return (try? Data(contentsOf: fileURL)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func delete() {
        SecItemDelete(base as CFDictionary)
        try? FileManager.default.removeItem(at: fileURL)
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var token: String?
    @Published var user: GHUser?
    @Published var scopeWarning: String?
    /// Raw X-OAuth-Scopes header (nil for fine-grained tokens).
    @Published var scopes: String?
    @Published var pendingZip: URL?

    var api: GitHubAPI? { token.map { GitHubAPI(token: $0) } }

    init() {
        ZipImport.cleanTemp()
        token = TokenStore.load()
        if token != nil { Task { await refreshUser() } }
    }

    func signIn(token: String) async throws {
        let (user, scopes) = try await GitHubAPI(token: token).user()
        TokenStore.save(token)
        self.token = token
        self.user = user
        self.scopes = scopes
        scopeWarning = Self.check(scopes)
    }

    func refreshUser() async {
        guard let api else { return }
        do {
            let (u, scopes) = try await api.user()
            user = u
            self.scopes = scopes
            scopeWarning = Self.check(scopes)
        } catch let e as GitHubError where e.status == 401 {
            signOut()
        } catch {}
    }

    func signOut() {
        TokenStore.delete()
        token = nil
        user = nil
        scopes = nil
        scopeWarning = nil
    }

    func receive(_ url: URL) {
        guard url.isFileURL, url.pathExtension.lowercased() == "zip" else { return }
        pendingZip = try? ZipImport.copyIn(url)
    }

    private static func check(_ scopes: String?) -> String? {
        guard let scopes else { return nil } // fine-grained token: no scope header
        let set = Set(scopes.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        var missing: [String] = []
        if !set.contains("repo") { missing.append("repo") }
        if !set.contains("workflow") { missing.append("workflow") }
        guard !missing.isEmpty else { return nil }
        return "Your token is missing the \(missing.joined(separator: " and ")) scope. "
            + (missing.contains("workflow") ? "Zips containing .github/workflows files will be rejected." : "Pushing may fail.")
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var pathEscaped: String { addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? self }
    var queryEscaped: String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}
