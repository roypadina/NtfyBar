import Foundation
import Observation
import os
import Testing
import NtfyBarCore
@testable import NtfyBarApp

private final class CommandLineTestBundleMarker: NSObject {}

@MainActor
struct CommandLineHostTests {
    @Test func programTalksToHostAndReadsSavedStateWhenItCloses() async throws {
        let server = ServerConfig(url: "https://example.invalid")
        let topic = TopicConfig(serverId: server.id, topic: "private-example-topic", label: "Notes")
        try await withSendingModel(session: Self.stubSession(), configure: { config in
            config.servers = [server]
            config.topics = [topic]
        }) { model, home in
            let sandbox = home.deletingLastPathComponent()
            let binary = try Self.testProgram()
            let host = CommandLineHost(model: model)
            let name = SendPort.name(environment: ["NTFYBAR_CONFIG_DIR": home.path])
            #expect(name == SendPort.name(environment: ["NTFYBAR_HOME": home.path]))
            let port = try #require(SendPort(name: name) { await host.run($0, input: $1, expires: $2) })
            defer { port.stop() }
            let linked = home.appendingPathComponent("ntfybar")
            try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: binary)

            let status = try await Self.child(binary, ["status", "--json"], home: home, temp: sandbox)
            #expect(status.exit == 0 && status.out.contains("\"running\": true"))
            let edit = try await Self.child(binary, ["settings", "set", "bellOpens", "menu"], home: home, temp: sandbox)
            #expect(edit.exit == 0)
            #expect(model.engine.config.bellOpens == .menu)
            let refused = try await Self.child(binary, ["send", "--topic", "Notes", "--text", "-"], home: home, temp: sandbox, input: "hello\n")
            #expect(refused.exit == 1 && refused.err.contains("Commands may not send"))
            let compose = try await Self.child(binary, ["compose", "--topic", "Notes", "--text", "-"], home: home, temp: sandbox, input: "first\r\nsecond")
            #expect(compose.exit == 0)
            #expect(model.publishDraft.message == "first\nsecond")
            for shell in ["/bin/bash", "/bin/zsh"] {
                let help = try await Self.child(linked, [], home: home, temp: sandbox, shell: shell)
                #expect(help.exit == 0 && help.out.contains("Usage: ntfybar"))
            }
            model.publishDraft.message = ""
            let workspace = sandbox.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: workspace) }
            let nested = workspace.appendingPathComponent("folder/nested")
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: workspace.appendingPathComponent("link"), withDestinationURL: nested)
            let actual = workspace.appendingPathComponent("folder/test.txt")
            try Data("test".utf8).write(to: actual)
            let composeFile = try await Self.child(binary, ["compose", "--topic", "Notes", workspace.path + "/link/../test.txt"],
                                                  home: home, temp: sandbox)
            #expect(composeFile.exit == 0)
            #expect(model.publishDraft.files.first?.url.path == CommandLineClient.realPath(actual.path))
            #if DEBUG
            let missingHome = try await Self.child(binary, ["status", "--json"], home: nil, temp: sandbox)
            #expect(missingHome.exit == 2 && missingHome.err.contains("NTFYBAR_HOME"))
            #endif
            let unknown = try await Self.child(binary, ["not-a-command"], home: home, temp: sandbox)
            #expect(unknown.exit == 2 && unknown.err.contains("ntfybar"))
            let invalidHome = try await Self.child(binary, ["status"], home: sandbox, temp: sandbox)
            #expect(invalidHome.exit == 2)

            port.stop()
            let closed = try await Self.child(binary, ["status", "--json"], home: home, temp: sandbox)
            #expect(closed.exit == 0 && closed.out.contains("\"running\": false"))
            let offline = try await Self.child(binary, ["plugins", "list", "--json"], home: home, temp: sandbox)
            #expect(offline.exit == 3 && offline.out.isEmpty && offline.err.contains("not-running"))
            let existing = home.appendingPathComponent("existing")
            let marker = Data("leave this alone".utf8)
            try marker.write(to: existing)
            let export = try await Self.child(binary, ["settings", "export", existing.path], home: home, temp: sandbox)
            #expect(export.exit == 1)
            #expect(try Data(contentsOf: existing) == marker)
            let linkedExport = home.appendingPathComponent("export-link")
            let missing = home.appendingPathComponent("missing")
            try FileManager.default.createSymbolicLink(at: linkedExport, withDestinationURL: missing)
            let rejectedLink = try await Self.child(binary, ["settings", "export", linkedExport.path], home: home, temp: sandbox)
            #expect(rejectedLink.exit == 1 && !FileManager.default.fileExists(atPath: missing.path))
            let new = home.appendingPathComponent("export.json")
            let saved = try await Self.child(binary, ["settings", "export", new.path], home: home, temp: sandbox)
            #expect(saved.exit == 0 && saved.out.isEmpty)
            #expect(try String(contentsOf: new, encoding: .utf8).contains("ntfybar-settings"))
            #expect((try FileManager.default.attributesOfItem(atPath: new.path)[.posixPermissions] as? Int) == 0o600)
        }
    }

    @Test func topicPermissionSaveDiscardAndRestoredDirtyRefusal() async throws {
        let server = ServerConfig(url: "https://example.invalid")
        let topic = TopicConfig(serverId: server.id, topic: "private-example-topic", label: "Notes")
        try await withSendingModel(session: Self.stubSession(), configure: {
            $0.servers = [server]
            $0.topics = [topic]
            $0.commands.allowProtected = true
        }) { model, _ in
            let engine = model.engine
            let edit = model.settingsEdits.topic(topic.id) { TopicEdit(topic) }
            let editor = TopicEditor(model: model, engine: engine, edit: edit) { _ in }
            for permission in [\TopicConfig.commandsReadFor, \TopicConfig.commandsSendFor] {
                #expect(!edit.commandPermission(permission, config: engine.config))
                edit.setCommandPermission(permission, on: true, config: engine.config)
                #expect(edit.commandPermission(permission, config: engine.config))
            }
            editor.save()
            let stored = engine.store.loadConfig()
            let saved = try #require(stored.topic(topic.id))
            #expect(stored.commandsMayRead(saved) && stored.commandsMaySend(saved))
            edit.draft.topic = "another-private-topic"
            #expect(edit.commandPermissionChanged(config: engine.config))
            edit.follow(edit.base)  // Discard Edit follows the saved base.
            #expect(edit.commandPermission(\.commandsReadFor, config: engine.config))
            edit.draft.topic = "another-private-topic"
            editor.save()
            let resaved = try #require(engine.store.loadConfig().topic(topic.id))
            #expect(resaved.commandsReadFor == nil && resaved.commandsSendFor == nil)

            edit.draft.label = "Unsaved"
            var drafts = Drafts()
            model.settingsEdits.saveDrafts(into: &drafts, config: engine.config, rules: [])
            let restored = AppModel(engine: engine)
            restored.settingsEdits.restoreDrafts(drafts, config: engine.config, rules: [])
            let host = CommandLineHost(model: restored)
            let command = try Self.command(["topics", "set", "Notes", "label", "Changed", "--json"])
            let refused = await host.run(command, input: nil)
            #expect(refused.exit == 1 && refused.err.contains("unsaved edit"))
            #expect(engine.config.topic(topic.id)?.label == "Notes")
        }
    }

    @Test func generalFieldsFollowACommandAndPublishRespectsTypedTitleAndTags() async throws {
        let server = ServerConfig(url: "https://example.invalid")
        let topic = TopicConfig(serverId: server.id, topic: "private-example-topic", label: "Notes")
        try await withSendingModel(session: Self.stubSession(), configure: {
            $0.servers = [server]
            $0.topics = [topic]
            $0.commands.allowProtected = true
        }) { model, _ in
            let engine = model.engine
            let draft = model.publishDraft
            var opened = 0
            let host = CommandLineHost(model: model, showPublish: { _ in opened += 1 })
            let edit = try Self.command(["settings", "set", "quietHours.start", "10:03", "quietHours.end", "12:20",
                                         "publish.deviceTag", "example-mac", "publish.title", "Example"])
            let changed = OSAllocatedUnfairLock(initialState: false)
            withObservationTracking {
                _ = engine.config.quietHours
                _ = engine.config.publish.deviceTag
            } onChange: { changed.withLock { $0 = true } }
            #expect(await host.run(edit, input: nil).exit == 0)
            #expect(changed.withLock { $0 })
            #expect(engine.config.quietHours.start == "10:03" && engine.config.quietHours.end == "12:20")
            #expect(engine.config.publish.deviceTag == "example-mac")
            #expect(draft.title == "Example")

            let compose = try Self.command(["compose", "--topic", "Notes", "--text", "hello", "--title", "From CLI", "--tags", "one,two", "--priority", "5"])
            draft.title = "Typed"
            #expect(await host.run(compose, input: nil).exit == 1)
            draft.title = "Example"
            draft.tags = "typed"
            #expect(await host.run(compose, input: nil).exit == 1)
            draft.tags = ""
            #expect(await host.run(compose, input: nil).exit == 0)
            #expect(opened == 1 && draft.topicId == topic.id)
            #expect(draft.title == "From CLI" && draft.tags == "one,two" && draft.priority == 5 && draft.message == "hello")
        }
    }

    @Test func systemSettingsReportTheActualValueAndReadHistoryInPlace() async throws {
        let server = ServerConfig(url: "https://example.invalid", auth: .token("SERVER_REPLY_SIGN_IN"))
        var topic = TopicConfig(serverId: server.id, topic: "private-example-topic", label: "Notes")
        try await withSendingModel(session: Self.stubSession(), configure: {
            $0.servers = [server]
            topic.commandsReadFor = $0.commandIdentity(for: topic)
            $0.topics = [topic]
        }) { model, _ in
            let host = CommandLineHost(model: model, readSystem: { ["launchAtLogin": .bool(false)] },
                                       writeSystem: { key, on in
                                           #expect(key == "launchAtLogin" && on)
                                       })
            let system = try Self.command(["settings", "set", "system.launchAtLogin", "on", "--json"])
            let systemAnswer = await host.run(system, input: nil)
            #expect(systemAnswer.exit == 1 && systemAnswer.out.contains("\"system.launchAtLogin\": false"))
            #expect(model.settingsEdits.commandSystemChanges == 1)

            let test = try Self.command(["servers", "test", server.id.uuidString, "--json"])
            let connection = await host.run(test, input: nil)
            #expect(connection.exit == 1 && connection.out.contains("\"result\""))
            #expect(!(connection.out + connection.err).contains("SERVER_REPLY_SIGN_IN"))
            let history = model.engine.history
            let time = Int64(Date().timeIntervalSince1970)
            for (index, origin) in [server.baseURL?.absoluteString, "https://old.example"].enumerated() {
                let ntfy = NtfyMessage(id: "m\(index)", time: time + Int64(index), topic: topic.topic, message: "body \(index)")
                let raw = String(decoding: try JSONEncoder().encode(ntfy), as: UTF8.self)
                let message = Message(topicId: topic.id, ntfy: ntfy, receivedAt: Date(), isCatchUp: false, raw: raw, server: origin)
                #expect(history.insert(message) == .inserted)
            }
            let query = try Self.command(["messages", "list", "--topic", "Notes", "--unread", "--limit", "1", "--json"])
            let messages = await host.run(query, input: nil)
            #expect(messages.exit == 0 && messages.out.contains("\"more\": true") && messages.out.contains("\"hidden\": true"))
            #expect(!messages.out.contains("body"))
            #expect(history.unreadCount(topicId: topic.id) == 2)
        }
    }

    @Test func statusDoesNotConsultSystemSettings() async throws {
        try await withSendingModel(session: Self.stubSession()) { model, _ in
            var reads = 0
            let host = CommandLineHost(model: model, readSystem: {
                reads += 1
                return ["launchAtLogin": .bool(false)]
            })
            let status = try Self.command(["status"])
            #expect(await host.run(status, input: nil).exit == 0)
            let export = try Self.command(["settings", "export", "-"])
            #expect(await host.run(export, input: nil).exit == 0)
            #expect(reads == 0)
            let settings = try Self.command(["settings", "get", "system.launchAtLogin"])
            #expect(await host.run(settings, input: nil).exit == 0)
            #expect(reads == 1)
        }
    }

    @Test func sandboxHostOmitsSystemAndRefusesAStaleComposeTopic() async throws {
        let server = ServerConfig(url: "https://example.invalid")
        let topic = TopicConfig(serverId: server.id, topic: "private-example-topic", label: "Notes")
        try await withSendingModel(session: Self.stubSession(), configure: {
            $0.servers = [server]
            $0.topics = [topic]
        }) { model, directory in
            let sandbox = CommandLineHost.live(model, environment: ["NTFYBAR_CONFIG_DIR": directory.path])
            let system = try Self.command(["settings", "list", "--json"])
            #expect(!(await sandbox.run(system, input: nil)).out.contains("system."))
            let host = CommandLineHost(model: model, showPublish: { _ in Issue.record("A stale compose opened Publish") })
            var disk = model.engine.config
            disk.topics[0].topic = "different-example-topic"
            try model.engine.store.saveConfig(disk)
            let compose = try Self.command(["compose", "--topic", "Notes", "--text", "example", "--json"])
            let answer = await host.run(compose, input: nil)
            #expect(answer.exit == 1 && answer.err.contains("\"busy\""))
            #expect(model.publishDraft.message.isEmpty && model.publishDraft.topicId == nil)
        }
    }

    @Test func installLinePrefersAUsableDirectoryAndQuotesTheProgram() {
        let executable = "/Applications/Example App.app/Contents/MacOS/NtfyBar"
        #expect(CommandLineSettingsGroup.installLine(executable: executable, writableDirectory: { _ in true })
                == "ln -sf \"\(executable)\" /opt/homebrew/bin/ntfybar")
        #expect(CommandLineSettingsGroup.installLine(executable: executable, writableDirectory: { $0 == "/usr/local/bin" })
                == "ln -sf \"\(executable)\" /usr/local/bin/ntfybar")
        #expect(CommandLineSettingsGroup.installLine(executable: executable, writableDirectory: { _ in false })
                == "sudo mkdir -p /usr/local/bin && sudo ln -sf \"\(executable)\" /usr/local/bin/ntfybar")
    }

    @Test func downloadDirectoryChecksTheResolvedPath() async throws {
        try await withSendingModel(session: Self.stubSession()) { _, data in
            let downloads = data.appendingPathComponent("Downloads")
            let home = data.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: home) }
            let library = home.appendingPathComponent("Library/Example")
            let allowed = home.appendingPathComponent("Documents/Example")
            let hidden = home.appendingPathComponent(".hidden/example")
            for url in [allowed, library, downloads, hidden] {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
            let link = home.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: downloads)
            for url in [home, library, hidden, data, downloads, link] {
                #expect(CommandLineHost.downloadDirectory(url.path, home: home.path, data: data.path) == nil)
            }
            #expect(CommandLineHost.downloadDirectory(allowed.path, home: home.path, data: data.path) == CommandLineClient.realPath(allowed.path))
        }
    }

    @Test func publishKeepsTheComposedTopicAndTreatsTheLastSentFieldsAsEmpty() {
        let draft = PublishDraft(title: "Default")
        let target = UUID()
        draft.prepareCommandTopic(target)
        draft.message = "example"
        draft.title = "Sent title"
        draft.tags = "one"
        draft.priority = 5
        let stored = draft.stored
        draft.selectDefaultTopic(UUID(), enabled: [])
        #expect(draft.topicId == target)
        draft.finish(draft.batch, result: (true, "Sent", 1))
        #expect(draft.isEmpty(defaultTitle: "Default"))
        draft.tags = "different"
        #expect(!draft.isEmpty(defaultTitle: "Default"))
        if let stored {
            draft.restore(stored)
            draft.selectDefaultTopic(UUID(), enabled: [])
            #expect(draft.topicId == target)
        }
    }

    private static func stubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CommandLineTestHTTP.self]
        return URLSession(configuration: config)
    }

    private static func command(_ args: [String]) throws -> Command {
        guard case .command(let command) = CLI.parse(args) else { throw CocoaError(.validationMissingMandatoryProperty) }
        return command
    }

    private static func testProgram() throws -> URL {
        var current = Bundle(for: CommandLineTestBundleMarker.self).bundleURL
        while current.path != "/" {
            for name in ["NtfyBar", "NtfyBarApp"] {
                let binary = current.appendingPathComponent(name)
                if FileManager.default.isExecutableFile(atPath: binary.path) { return binary }
            }
            current.deleteLastPathComponent()
        }
        throw CocoaError(.fileNoSuchFile)
    }

    private nonisolated static func child(_ binary: URL, _ arguments: [String], home: URL?, temp: URL,
                                          input: String = "", shell: String = "/bin/bash") async throws -> CLIAnswer {
        try await offMain {
            let process = Process()
            // Keep argv[0] as invoked, including for the link with no arguments.
            process.executableURL = URL(fileURLWithPath: shell)
            process.arguments = ["-f", "-c", "exec \"$@\"", "cli-test", binary.path] + arguments
            let fakeHome = home?.path ?? temp.path
            var environment = ["TMPDIR": temp.path + "/", "HOME": fakeHome, "CFFIXED_USER_HOME": fakeHome]
            if let home { environment["NTFYBAR_HOME"] = home.path }
            process.environment = environment
            process.currentDirectoryURL = home ?? temp
            let incoming = Pipe(), out = Pipe(), err = Pipe()
            process.standardInput = incoming
            process.standardOutput = out
            process.standardError = err
            try process.run()
            try incoming.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try incoming.fileHandleForWriting.close()
            let stdout = out.fileHandleForReading.readDataToEndOfFile()
            let stderr = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return CLIAnswer(out: String(decoding: stdout, as: UTF8.self), err: String(decoding: stderr, as: UTF8.self), exit: process.terminationStatus)
        }
    }
}


private final class CommandLineTestHTTP: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("SERVER_REPLY_SIGN_IN".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
