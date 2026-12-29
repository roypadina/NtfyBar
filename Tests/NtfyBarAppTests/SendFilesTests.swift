import Foundation
import Testing
import NtfyBarCore
@testable import NtfyBarApp

@MainActor
struct SendFilesTests {
    @Test func publishAddsFilesOnceAndReportsSkippedFoldersInTheDraft() async throws {
        try await withSendingModel { model, directory in
            let photo = directory.appendingPathComponent("photo.jpg")
            let old = directory.appendingPathComponent("old.jpg")
            let draft = model.publishDraft
            draft.message = "Keep this"
            _ = draft.addFiles([old])
            model.notifier.sink = { _ in Issue.record("A mixed selection uses the draft status line") }
            let command = SendCommand(topic: nil, files: [photo.path, directory.path, old.path])
            let result = await model.receiveSend(command) { model, files, skippedFolders in
                _ = model.publishDraft.addFiles(files, skippedFolders: skippedFolders)
            }
            #expect(result.ok)
            #expect(draft.files.map(\.url) == [old, photo])
            #expect(draft.message == "Keep this")
            #expect(draft.status == "Couldn't send: folders can't be sent. Zip it first.")
        }
    }

    @Test func folderOnlyOrNoFilesDoesNotOpenPublish() async throws {
        try await withSendingModel { model, directory in
            var notices: [String] = []
            model.notifier.sink = { notices.append($0.title) }
            let folder = await model.receiveSend(SendCommand(topic: nil, files: [directory.path])) { _, _, _ in
                Issue.record("A folder-only selection should not open Publish")
            }
            #expect(folder == SendResult(ok: false, text: "Couldn't send: folders can't be sent. Zip it first."))
            let empty = await model.receiveSend(SendCommand(topic: "Notes", files: [])) { _, _, _ in
                Issue.record("An empty selection should not open Publish")
            }
            #expect(empty == SendResult(ok: false, text: "No files to send."))
            #expect(notices == [folder.text])
        }
    }

    @Test func missingAndAmbiguousTopicsOpenPublishWithTheRightNotice() async throws {
        let server = ServerConfig(url: "https://example.invalid")
        try await withSendingModel(configure: {
            $0.servers = [server]
            $0.topics = [
                TopicConfig(serverId: server.id, topic: "notes", label: "Notes"),
                TopicConfig(serverId: server.id, topic: "work", label: "Notes")
            ]
        }) { model, directory in
            let photo = directory.appendingPathComponent("photo.jpg")
            var notices: [NotificationText] = []
            model.notifier.sink = { notices.append($0) }
            for (topic, text) in [
                ("Other", "No topic with that name is on. Choose one in Publish."),
                ("Notes", "More than one topic has that name. Choose one in Publish."),
                ("off", "No topic is on. Add one or turn one on in Settings.")
            ] {
                if topic == "off" { try model.engine.update { for i in $0.topics.indices { $0.topics[i].enabled = false } } }
                var shown: [URL] = []
                let result = await model.receiveSend(SendCommand(topic: topic, files: [photo.path])) { _, files, folders in
                    shown = files
                    #expect(!folders)
                }
                #expect(shown == [photo])
                #expect(result == SendResult(ok: false, text: "Nothing was sent\n" + text))
            }
            #expect(notices.map(\.title) == Array(repeating: "Nothing was sent", count: 3))
            #expect(notices.map(\.body) == ["No topic with that name is on. Choose one in Publish.",
                                          "More than one topic has that name. Choose one in Publish.",
                                          "No topic is on. Add one or turn one on in Settings."])
        }
    }

    @Test func immediateSendUsesConfiguredSenderAndLeavesDraftAloneOnSuccessAndFailure() async throws {
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [SendFileProtocol.self]
        let session = URLSession(configuration: sessionConfig)
        defer { session.invalidateAndCancel() }
        let server = ServerConfig(url: "https://example.invalid")
        let topic = TopicConfig(serverId: server.id, topic: "notes", label: "Notes")
        try await withSendingModel(session: session, configure: {
            $0.servers = [server]
            $0.topics = [topic]
            $0.publish.deviceTag = "home-mac"
            $0.publish.lastTopicId = topic.id
        }) { model, directory in
            let draft = model.publishDraft
            draft.title = "Draft title"
            draft.message = "Keep this"
            draft.tags = "draft"
            _ = draft.addFiles([directory.appendingPathComponent("old.jpg")])
            let saved = try ConfigStore.encoder.encode(draft.stored)
            for file in ["photo.jpg", "blocked.jpg"] {
                let url = directory.appendingPathComponent(file)
                try Data("Example photo".utf8).write(to: url)
                let files = file == "photo.jpg" ? [directory.path, url.path] : [url.path]
                let result = await model.receiveSend(SendCommand(topic: "Notes", files: files)) { _, _, _ in
                    Issue.record("An immediate send should not open Publish")
                }
                #expect(result.ok == (file == "photo.jpg"))
                let expected = file == "photo.jpg" ? "Sent to “Notes” · 1 file\nCouldn't send: folders can't be sent. Zip it first."
                    : "Couldn't send: not allowed on this topic"
                #expect(result.text == expected)
                #expect(try ConfigStore.encoder.encode(draft.stored) == saved)
                #expect(draft.status.isEmpty)
            }
        }
    }
}

private final class SendFileProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(url.path == "/notes")
        #expect(request.httpMethod == "PUT")
        #expect(query.contains(URLQueryItem(name: "title", value: "Home Mac")))
        #expect(query.contains(URLQueryItem(name: "tags", value: "home-mac")))
        let status = query.contains(URLQueryItem(name: "filename", value: "blocked.jpg")) ? 403 : 200
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
