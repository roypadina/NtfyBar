import Foundation
import UniformTypeIdentifiers

/// Attachment download rules. Message content is attacker-controlled: only http(s) URLs, the
/// server's credentials go to that server only, and files stay inside the selected folder.
public enum AttachmentFile {
    /// Auto-download skips anything bigger; the popup buttons still work.
    public static let maxAutoBytes: Int64 = 100 * 1024 * 1024
    /// Text is copied first, the file at least this long after, so clipboard managers keep both.
    public static let copyGapSec: Double = 1

    public static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/NtfyBar", isDirectory: true)
    }

    public enum FolderAction: Equatable, Sendable { case reveal(URL), openFolder(URL) }

    /// Open folder: select the saved file when it still exists, else show the download folder.
    public static func folderAction(saved: URL?, in dir: URL = directory, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> FolderAction {
        if let saved, exists(saved) { return .reveal(saved) }
        return .openFolder(dir)
    }

    public static func autoDownloadAllowed(size: Int64?) -> Bool { (size ?? 0) <= maxAutoBytes }

    public static let maxTextClipBytes: Int64 = 1024 * 1024

    /// Long text that travels as a file: NtfyBar's and Windows' `clip.txt`, or the server's
    /// `attachment.txt` for an over-long text body. Handled as text, not as a file. Any other
    /// `.txt` (e.g. notes.txt from Finder) stays a file.
    public static func isTextClip(_ a: NtfyAttachment?) -> Bool {
        guard let a, a.name == "clip.txt" || a.name == "attachment.txt",
              a.type?.lowercased().hasPrefix("text/plain") == true, let size = a.size else { return false }
        return size <= maxTextClipBytes
    }

    /// Authorization header only when scheme + host + port equal the server's base URL.
    public static func authHeader(for url: URL, server: ServerConfig?) -> String? {
        server?.authorizationHeader(for: url)
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        guard let origin = ServerConfig.origin(of: a) else { return false }
        return origin == ServerConfig.origin(of: b)
    }

    /// One path component, no `..`, no leading dots, never empty.
    public static func sanitizedName(_ raw: String?, fallbackURL: URL? = nil) -> String {
        func clean(_ s: String) -> String {
            let last = s.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? ""
            var n = String(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != ":" })
                .replacingOccurrences(of: "..", with: "_")
            n = n.trimmingCharacters(in: .whitespaces)
            while n.hasPrefix(".") { n.removeFirst() }
            return shortened(n)
        }
        for candidate in [raw, fallbackURL?.lastPathComponent] {
            if let candidate, case let n = clean(candidate), !n.isEmpty { return n }
        }
        return "attachment"
    }

    /// The disk takes 255 bytes, and one letter can be many: 200 leave room for " (2)". A cut name keeps its type.
    private static func shortened(_ name: String) -> String {
        guard name.count > 120 || name.utf8.count > 200 else { return name }
        let ext = (name as NSString).pathExtension
        let end = ext.isEmpty || ext.utf8.count > 16 ? "" : "." + ext
        var stem = name.dropLast(end.count).prefix(120 - end.count)
        while stem.utf8.count + end.utf8.count > 200 { stem.removeLast() }
        if stem.isEmpty { stem = "attachment" }  // one letter with hundreds of marks: never a hidden ".type"
        return stem + end
    }

    /// "photo.jpg" -> "photo (2).jpg" -> "photo (3).jpg" ... until `exists` says no.
    public static func uniqueName(_ name: String, exists: (String) -> Bool) -> String {
        guard exists(name) else { return name }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var i = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) (\(i))" : "\(stem) (\(i)).\(ext)"
            if !exists(candidate) { return candidate }
            i += 1
        }
    }

    /// No cookies, no cache.
    public static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    public struct Failure: Error, LocalizedError {
        public let errorDescription: String?
        public init(errorDescription: String?) { self.errorDescription = errorDescription }
    }

    public enum DownloadError: Error, LocalizedError, Equatable {
        case http(Int), tooLarge

        public var errorDescription: String? {
            switch self {
            case let .http(code): "attachment download failed: HTTP \(code)"
            case .tooLarge: "attachment over 100 MB"
            }
        }
    }

    static let rasterTypes: Set<UTType> = [.png, .jpeg, .gif, .bmp, .tiff, .heic]
    private static let quarantineKey = "com.apple.quarantine"

    static func quarantine(_ file: URL) {
        let value = "0081;\(String(Int(Date().timeIntervalSince1970), radix: 16));NtfyBar;"
        _ = value.withCString { setxattr(file.path, quarantineKey, $0, strlen($0), 0, XATTR_NOFOLLOW) }
    }

    public static func canOpen(_ file: URL) -> Bool {
        guard file.isFileURL, (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              getxattr(file.path, quarantineKey, nil, 0, 0, XATTR_NOFOLLOW) > 0,
              !FileManager.default.isExecutableFile(atPath: file.path),
              let type = UTType(filenameExtension: file.pathExtension), !type.isDynamic, !type.conforms(to: .script) else { return false }
        return rasterTypes.contains(type) || type == .plainText || type == .utf8PlainText
            || type == .pdf || type.conforms(to: .audio) || type.conforms(to: .movie)
    }

    /// Drops credentials when a redirect leaves the origin they were meant for.
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse,
                        newRequest req: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            var req = req
            if let from = task.originalRequest?.url, let to = req.url {
                guard SafeOpen.isAllowed(to) else { return completionHandler(nil) }
                if !sameOrigin(from, to) { req.setValue(nil, forHTTPHeaderField: "Authorization") }
            }
            completionHandler(req)
        }
    }

    /// A text clip's content (≤ 1 MB, UTF-8), same credential rules as `download`; nothing is saved.
    public static func downloadText(_ a: NtfyAttachment, server: ServerConfig?, session: URLSession = AttachmentFile.session) async throws -> String {
        guard let url = SafeOpen.url(a.url) else { throw Failure(errorDescription: "attachment has no http(s) URL") }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue(authHeader(for: url, server: server), forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: req, delegate: RedirectGuard())
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw Failure(errorDescription: "attachment download failed: HTTP \(http.statusCode)")
        }
        guard Int64(data.count) <= maxTextClipBytes, let text = String(data: data, encoding: .utf8) else {
            throw Failure(errorDescription: "text attachment is not UTF-8 text up to 1 MB")
        }
        return text
    }

    /// Downloads into `directory` (created on demand) and returns the saved file.
    public static func download(_ a: NtfyAttachment, server: ServerConfig?, to dir: URL = directory,
                                session: URLSession = AttachmentFile.session) async throws -> URL {
        guard let url = SafeOpen.url(a.url) else { throw Failure(errorDescription: "attachment has no http(s) URL") }
        var req = URLRequest(url: url)
        req.setValue(authHeader(for: url, server: server), forHTTPHeaderField: "Authorization")
        let (tmp, response) = try await session.download(for: req, delegate: RedirectGuard())
        defer { try? FileManager.default.removeItem(at: tmp) }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw DownloadError.http(http.statusCode)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return try placing.withLock {
            let name = uniqueName(sanitizedName(a.name, fallbackURL: url)) {
                // A link to a file that is gone holds the name too.
                (try? fm.attributesOfItem(atPath: dir.appendingPathComponent($0).path)) != nil
            }
            let dest = dir.appendingPathComponent(name)
            guard dest.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL else {
                throw Failure(errorDescription: "refused to write outside the download folder")
            }
            try fm.moveItem(at: tmp, to: dest)
            quarantine(dest)
            return dest
        }
    }

    /// One at a time from the free name to the finished file: files that arrive together often have the same name.
    private static let placing = NSLock()
}
