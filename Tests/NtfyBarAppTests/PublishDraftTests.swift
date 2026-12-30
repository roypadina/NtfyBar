import Foundation
import Testing
import NtfyBarCore
@testable import NtfyBarApp

@MainActor
struct PublishDraftTests {
    private let first = URL(fileURLWithPath: "/example/first.txt")
    private let second = URL(fileURLWithPath: "/example/second.txt")

    @Test func partialPublishLeavesOnlyUnsentItems() {
        let draft = PublishDraft(title: "Example", message: "First message", files: [first, second])
        let batch = draft.batch
        #expect(batch.items == [.text("First message"), .file(first), .file(second)])
        draft.finish(batch, result: (ok: false, text: "Sent 2 of 3 messages before the send failed (too large for the server).", sent: 2))
        #expect(draft.batch.items == [.file(second)])
        #expect(draft.failed)
        #expect(draft.status == "Sent 2 of 3 messages before the send failed (too large for the server).")
    }

    @Test func partialSendReportsTheAcceptedCount() async throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString)
        let store = ConfigStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        var config = Config()
        let server = ServerConfig(url: "https://publish.example")
        let topic = TopicConfig(serverId: server.id, topic: "example", label: "Example")
        config.servers = [server]
        config.topics = [topic]
        try store.saveConfig(config)
        let file = directory.appendingPathComponent("example.txt")
        try Data("Example attachment".utf8).write(to: file)

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [RejectAttachment.self]
        let session = URLSession(configuration: sessionConfig)
        defer { session.invalidateAndCancel() }
        let model = AppModel(engine: try Engine(store: store, session: session))
        let draft = model.publishDraft
        draft.topicId = topic.id
        draft.message = "Example message"
        _ = draft.addFiles([file])
        let batch = draft.batch
        var left: [[Outgoing]] = []
        let result = await model.send(batch.items, topicId: topic.id, title: draft.title, tags: [], priority: 3) {
            draft.remove(batch, sent: $0)
            left.append(draft.batch.items)
        }
        #expect(left == [[.file(file)]])  // gone as soon as it is out, for a quit in the middle
        draft.message = "Example message"  // typed again meanwhile
        draft.finish(batch, result: result)
        #expect(result.sent == 1)
        #expect(draft.status == "Sent 1 of 2 messages before the send failed (too large for the server).")
        #expect(draft.batch.items == [.text("Example message"), .file(file)])
    }

    @Test func successfulPublishKeepsNewTextAndFiles() {
        let draft = PublishDraft(title: "Example", message: "First message", files: [first])
        let batch = draft.batch
        draft.message += "\r\n\nSecond message"
        _ = draft.addFiles([second])
        draft.title = "Next"
        draft.tags = "tag"
        draft.priority = 5
        draft.finish(batch, result: (ok: true, text: "Sent", sent: 2))
        #expect(draft.batch.items == [.text("Second message"), .file(second)])
        #expect(draft.title == "Next")
        #expect(draft.tags == "tag")
        #expect(draft.priority == 5)
    }

    @Test func aMessageNeverMovesToAnotherTopicByItself() {
        let own = UUID(), other = UUID()
        let draft = PublishDraft(title: "Example")
        draft.selectDefaultTopic(own, enabled: [own, other])
        #expect(draft.topicId == own)
        draft.message = "For one topic"
        draft.selectDefaultTopic(other, enabled: [other])
        #expect(draft.topicId == own)
        draft.message = ""
        draft.selectDefaultTopic(other, enabled: [other])
        #expect(draft.topicId == other)
        let fromFinder = PublishDraft(title: "Example", files: [first])
        fromFinder.selectDefaultTopic(nil, enabled: [other])
        #expect(fromFinder.topicId == other)
    }

    @Test func publishKeepsReplacementTextAndReaddedFile() {
        let draft = PublishDraft(title: "Example", message: "Old text", files: [first])
        let batch = draft.batch
        draft.message = "Rewritten text"
        draft.files.removeAll()
        _ = draft.addFiles([first])
        draft.finish(batch, result: (ok: true, text: "Sent", sent: 2))
        #expect(draft.batch.items == [.text("Rewritten text"), .file(first)])
        let word = PublishDraft(title: "Example", message: "hi"), sent = word.batch
        word.message = "history"  // starts like the sent text, but is not a continuation of it
        word.finish(sent, result: (ok: true, text: "Sent", sent: 1))
        #expect(word.message == "history")
    }
}

private final class RejectAttachment: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let status = request.httpMethod == "POST" ? 200 : 413
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
