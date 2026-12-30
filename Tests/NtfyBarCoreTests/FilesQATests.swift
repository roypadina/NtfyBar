import Foundation
import XCTest
@testable import NtfyBarCore

final class FilesQATests: QACase {
    private func serveBytes(_ host: String) {
        StubProtocol.register(host) { _, _ in [.status(200), .data(Data("echo qa".utf8)), .end] }
    }

    func test_FL05_aHostileNameStaysInsideARecreatedFolder() async throws {
        let host = uniqueHost()
        serveBytes(host)
        let dir = sandbox.appendingPathComponent("a/b/downloads", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path), "HARNESS: the folder exists already")
        var report = ""
        for name in ["../../x.command", ".zshrc"] {
            let attachment = NtfyAttachment(name: name, url: "https://\(host)/file/f", type: "text/plain", size: 7)
            let saved = try await AttachmentFile.download(attachment, server: nil, to: dir, session: StubProtocol.session())
            let quarantined = getxattr(saved.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) > 0
            report += "\(name) -> \(saved.path.dropFirst(sandbox.path.count)), quarantined \(quarantined), canOpen \(AttachmentFile.canOpen(saved))\n"
            XCTAssertEqual(saved.deletingLastPathComponent().standardizedFileURL.path, dir.standardizedFileURL.path, name)
            XCTAssertFalse(saved.lastPathComponent.hasPrefix("."), name)
            XCTAssert(quarantined, name)
            if name.hasSuffix(".command") { XCTAssertFalse(AttachmentFile.canOpen(saved), name) }
        }
        evidence("then-saved.txt", report)
        let kept = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(kept.count, 2, "\(kept)")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.appendingPathComponent("a").path), ["b"])
    }
}
