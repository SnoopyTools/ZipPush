import Foundation
import ZIPFoundation

struct LocalFile: Identifiable, Sendable {
    var id: String { path }
    let path: String
    let url: URL
    let mode: String // 100644, 100755 or 120000 (symlink)
    let size: Int
}

struct ExtractedZip: Sendable {
    let name: String
    let extractedDir: URL
    /// Set when everything in the zip sits inside a single top-level folder.
    let wrapperFolder: String?

    func files(flatten: Bool) throws -> [LocalFile] {
        var root = extractedDir
        if flatten, let w = wrapperFolder { root = extractedDir.appendingPathComponent(w, isDirectory: true) }
        var out: [LocalFile] = []
        try ZipPrep.scan(root, prefix: "", into: &out)
        return out.sorted { $0.path < $1.path }
    }
}

enum ZipPrep {
    static let junkNames: Set<String> = [".DS_Store", "__MACOSX", ".git", "Thumbs.db"]
    static func isJunk(_ name: String) -> Bool { junkNames.contains(name) || name.hasPrefix("._") }

    static func extract(_ zipURL: URL) throws -> ExtractedZip {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("gitxplore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.unzipItem(at: zipURL, to: dir)

        let top = try fm.contentsOfDirectory(atPath: dir.path).filter { !isJunk($0) }
        var wrapper: String?
        if top.count == 1 {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dir.appendingPathComponent(top[0]).path, isDirectory: &isDir), isDir.boolValue {
                wrapper = top[0]
            }
        }
        return ExtractedZip(name: zipURL.deletingPathExtension().lastPathComponent, extractedDir: dir, wrapperFolder: wrapper)
    }

    static func scan(_ dir: URL, prefix: String, into out: inout [LocalFile]) throws {
        let fm = FileManager.default
        for name in try fm.contentsOfDirectory(atPath: dir.path) where !isJunk(name) {
            let url = dir.appendingPathComponent(name)
            let rel = prefix.isEmpty ? name : prefix + "/" + name
            let attrs = try fm.attributesOfItem(atPath: url.path)
            let type = attrs[.type] as? FileAttributeType
            if type == .typeSymbolicLink {
                out.append(LocalFile(path: rel, url: url, mode: "120000", size: 0))
            } else if type == .typeDirectory {
                try scan(url, prefix: rel, into: &out)
            } else if type == .typeRegular {
                let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
                let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
                out.append(LocalFile(path: rel, url: url, mode: (perms & 0o111) != 0 ? "100755" : "100644", size: size))
            }
        }
    }
}

enum ZipImport {
    /// Copies an imported/shared file into our temp folder so we keep access to it.
    static func copyIn(_ url: URL) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        try fm.copyItem(at: url, to: dest)
        return dest
    }

    static func cleanTemp() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        for name in (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? []
        where name.hasPrefix("gitxplore-") || name.hasPrefix("import-") {
            try? fm.removeItem(at: tmp.appendingPathComponent(name))
        }
    }
}
