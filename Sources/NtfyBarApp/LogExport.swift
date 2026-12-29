import Foundation
import NtfyBarCore
import OSLog

enum LogExport {
    struct Entry {
        let time: Date
        let level: String
        let category: String
        let text: String
    }

    static func export() throws -> URL? {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/NtfyBar")
        return try write((try? entries()) ?? [], to: folder)
    }

    private static func entries() throws -> [Entry] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        return try store.getEntries().compactMap { entry in
            guard let log = entry as? OSLogEntryLog, log.subsystem == Log.subsystem else { return nil }
            let level = switch log.level {
            case .debug: "debug"
            case .info: "info"
            case .notice: "notice"
            case .error: "error"
            case .fault: "fault"
            default: "unknown"
            }
            return Entry(time: log.date, level: level, category: log.category, text: log.composedMessage)
        }
    }

    /// Written beside it and moved into place, so the file has mode 600 from the start and a symlink there is replaced, not followed.
    static func write(_ entries: [Entry], to folder: URL) throws -> URL? {
        guard !entries.isEmpty else { return nil }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let date = ISO8601DateFormatter()
        let text = entries.map { entry in
            [date.string(from: entry.time), entry.level, entry.category, entry.text]
                .map { $0.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ") }
                .joined(separator: " ") + "\n"
        }.joined()
        let temporary = folder.appendingPathComponent(".\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard FileManager.default.createFile(atPath: temporary.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let file = folder.appendingPathComponent("NtfyBar.log")
        guard rename(temporary.path, file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return file
    }
}
