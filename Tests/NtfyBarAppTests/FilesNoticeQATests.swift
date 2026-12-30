import AppKit
import XCTest
@testable import NtfyBarApp
@testable import NtfyBarCore

/// Answers every request of a session in process and remembers it; nothing reaches the network.
final class QANetStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [String] = []

    static func requests(_ host: String) -> [String] { lock.withLock { log.filter { $0.contains(host) } } }

    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [QANetStub.self]
        return URLSession(configuration: c)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.log.append("\(request.httpMethod ?? "GET") \(request.url!.absoluteString)") }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"id":"qa"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// A topic that notifies (never a popup: nothing may reach the screen) and downloads by itself.
@MainActor
private func downloadingApp(_ sandbox: URL, folder: URL) throws -> QAApp {
    try QAApp(sandbox: sandbox, topics: ["Notes"]) {
        $0.downloadDir = folder.path
        $0.topics[0].downloadAttachments = true
        $0.topics[0].alerts = TopicConfig.defaultAlerts.mapValues { _ in AlertBand(show: .notification) }
    }
}

@MainActor
private func fileMessage(_ app: QAApp, _ id: String, host: String, priority: Int = 3) throws -> Message {
    var m = app.add(id, store: false)
    m.ntfy.priority = priority
    m.ntfy.attachment = NtfyAttachment(name: "report.bin", url: "https://\(host)/file/report.bin")
    m.raw = String(decoding: try JSONEncoder().encode(m.ntfy), as: UTF8.self)
    app.engine.history.insert(m)
    return m
}

/// The effects the engine would hand to the app for this message.
@MainActor
private func deliver(_ m: Message, _ app: QAApp) {
    app.model.performer.perform(app.engine.dispatcher.plan(m, topic: app.engine.config.topics[0], config: app.engine.config))
}

@MainActor
private final class Gate {
    var release: (() -> Void)?
    func wait() async { await withCheckedContinuation { c in release = { c.resume() } } }
}

final class FilesNoticeQATests: QACase {
    @MainActor
    func test_FL04_unusableDownloadFolderStillAnnouncesTheMessage() async throws {
        let fm = FileManager.default
        let host = "fl04-\(UUID().uuidString.prefix(8).lowercased()).invalid"
        let folder = sandbox.appendingPathComponent("downloads")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let app = try downloadingApp(sandbox, folder: folder)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            app.close()
        }
        let session = QANetStub.session()
        app.model.performer.fetchAttachment = { a, server, dir in
            try await AttachmentFile.download(a, server: server, to: dir, session: session)
        }
        func copies() -> [String] { (fm.enumerator(atPath: sandbox.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".bin") } }

        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        guard !fm.isWritableFile(atPath: folder.path) else { return XCTFail("HARNESS: the folder stayed writable") }
        deliver(try fileMessage(app, "readonly", host: host), app)
        let first = await qaEventually { !app.posted.isEmpty }
        XCTAssertTrue(first, "no notification with a read-only download folder")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(app.posted.map(\.body), ["Body readonly\nreport.bin: download failed"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [])
        XCTAssertEqual(copies(), [])
        evidence("then-read-only.txt", app.posted.map { "\($0.title) | \($0.body)" }.joined(separator: "\n"))

        app.clearPosted()
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try fm.removeItem(at: folder)
        try Data("plain".utf8).write(to: folder)
        deliver(try fileMessage(app, "plainfile", host: host), app)
        let second = await qaEventually { !app.posted.isEmpty }
        XCTAssertTrue(second, "no notification with a file in place of the download folder")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(app.posted.map(\.body), ["Body plainfile\nreport.bin: download failed"])
        XCTAssertEqual(try String(contentsOf: folder, encoding: .utf8), "plain")
        XCTAssertEqual(copies(), [])
        XCTAssertEqual(QANetStub.requests(host).count, 2, "HARNESS: both files must reach the download")
        evidence("then-plain-file.txt", app.posted.map { "\($0.title) | \($0.body)" }.joined(separator: "\n"))
    }

    @MainActor
    func test_FL07_notificationWaitsForTheAutomaticDownload() async throws {
        let app = try downloadingApp(sandbox, folder: sandbox)
        defer { app.close() }
        let file = sandbox.appendingPathComponent("report.bin")
        try Data("fake".utf8).write(to: file)
        let gate = Gate()
        app.model.performer.fetchAttachment = { _, _, _ in await gate.wait(); return file }
        deliver(try fileMessage(app, "urgent", host: "fl07.invalid", priority: 5), app)
        let started = await qaEventually { gate.release != nil }
        XCTAssertTrue(started, "HARNESS: the download did not start")
        try await Task.sleep(for: .seconds(1))
        let before = app.posted
        evidence("when-unanswered.txt", "notifications after 1 s without the file: \(before.count)")
        XCTAssertEqual(before.count, 0)  // PD-8 A: today
        gate.release?()
        let after = await qaEventually { !app.posted.isEmpty }
        XCTAssertTrue(after)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(app.posted.map(\.body), ["report.bin saved"])
        evidence("then-after.txt", app.posted.map { "\($0.title) | \($0.body)" }.joined(separator: "\n"))
    }
}
