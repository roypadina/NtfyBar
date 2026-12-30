import Foundation
import XCTest
@testable import NtfyBarCore

final class FileNamesQATests: QACase {
    /// Downloads an attachment called `name` into `dir` from a stub server.
    private func download(_ name: String, to dir: URL) async -> Result<URL, Error> {
        let host = uniqueHost()
        StubProtocol.register(host) { _, _ in [.status(200), .data(Data("qa".utf8)), .end] }
        let attachment = NtfyAttachment(name: name, url: "https://\(host)/file/f", size: 2)
        do { return .success(try await AttachmentFile.download(attachment, server: nil, to: dir, session: StubProtocol.session())) }
        catch { return .failure(error) }
    }

    /// A directory URL, as `Config.downloadFolder` is: `download` compares it with the file's parent.
    private var downloads: URL { sandbox.appendingPathComponent("downloads", isDirectory: true) }

    func test_FL01_aLongNonLatinNameIsSaved() async throws {
        let name = String(repeating: "文", count: 100) + ".pdf"
        XCTAssertGreaterThan(name.utf8.count, 255, "HARNESS: not too long")
        let result = await download(name, to: downloads)
        evidence("then-result.txt", "\(name.utf8.count) bytes -> \(result)")
        guard case let .success(file) = result else { return XCTFail("not saved: \(result)") }
        XCTAssertLessThanOrEqual(file.lastPathComponent.utf8.count, 255)
        XCTAssertEqual(file.pathExtension, "pdf")
        XCTAssertEqual(try? FileManager.default.contentsOfDirectory(atPath: downloads.path).count, 1)
    }

    func test_FL02_aCutNameKeepsItsExtension() {
        let name = String(repeating: "a", count: 196) + ".pdf"
        let cut = AttachmentFile.sanitizedName(name)
        evidence("then-name.txt", "\(name.count) characters -> \(cut.count): \(cut)")
        XCTAssertLessThanOrEqual(cut.count, 120)
        XCTAssert(cut.hasSuffix(".pdf"), cut)
    }

    func test_FL03_aBrokenLinkWithTheNameDoesNotStopTheDownload() async throws {
        let dir = downloads
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let missing = sandbox.appendingPathComponent("elsewhere/gone.txt")
        let link = dir.appendingPathComponent("a.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: missing)
        let result = await download("a.txt", to: dir)
        evidence("then-result.txt", "\(result)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path), "written through the link")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), missing.path)
        guard case let .success(file) = result else { return XCTFail("not saved: \(result)") }
        XCTAssertEqual(file.lastPathComponent, "a (2).txt")
    }

    func test_FL08_aCutNameIsNeverAHiddenFile() {
        let name = "a" + String(repeating: "\u{301}", count: 300) + ".zshrc"
        let cut = AttachmentFile.sanitizedName(name)
        evidence("then-name.txt", "\(name.utf8.count) bytes -> \(cut)")
        XCTAssertFalse(cut.hasPrefix("."), cut)
        XCTAssert(cut.hasSuffix(".zshrc"), cut)
    }
}
