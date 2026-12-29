import Foundation
import XCTest
@testable import NtfyBarApp

final class LogExportTests: XCTestCase {
    private let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory())
        .resolvingSymlinksInPath()
        .appendingPathComponent("log-export-\(UUID().uuidString)", isDirectory: true)
    private let entry = LogExport.Entry(time: Date(timeIntervalSince1970: 0), level: "info", category: "stream", text: "First\nSecond")

    func testLogIsPrivateAndAtomicallyReplacedOneLinePerEntry() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try XCTUnwrap(LogExport.write([entry], to: folder))
        XCTAssertEqual(file.lastPathComponent, "NtfyBar.log")
        let before = try FileHandle(forReadingFrom: file)
        defer { try? before.close() }
        XCTAssertEqual(try permissions(file), 0o600)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let later = LogExport.Entry(time: Date(timeIntervalSince1970: 1), level: "error", category: "app", text: "Example")
        XCTAssertEqual(try LogExport.write([entry, later], to: folder), file)
        XCTAssertEqual(try permissions(file), 0o600)
        let firstLine = "1970-01-01T00:00:00Z info stream First Second\n"
        XCTAssertEqual(String(decoding: try XCTUnwrap(before.readToEnd()), as: UTF8.self), firstLine)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), firstLine + "1970-01-01T00:00:01Z error app Example\n")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["NtfyBar.log"])
    }

    func testEmptyLogWritesNothingAndASymlinkIsReplacedNotFollowed() throws {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: folder) }
        XCTAssertNil(try LogExport.write([], to: folder))
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let other = folder.appendingPathComponent("other.txt")
        try "Example".write(to: other, atomically: true, encoding: .utf8)
        let log = folder.appendingPathComponent("NtfyBar.log")
        try fm.createSymbolicLink(at: log, withDestinationURL: other)
        XCTAssertEqual(try LogExport.write([entry], to: folder), log)
        XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "Example")
        XCTAssertEqual(try fm.attributesOfItem(atPath: log.path)[.type] as? FileAttributeType, .typeRegular)
    }

    private func permissions(_ file: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
    }
}
