import Foundation
import Testing
@testable import NtfyBarCore

struct SendCommandTests {
    private let directory = URL(fileURLWithPath: "/example", isDirectory: true)

    @Test func sendOptionsResolveFilesInOrderAndDropDoubles() throws {
        let command = try SendCommand.parse(
            ["--topic", " Notes ", "--send", "photo.jpg", "sub/../photo.jpg", " ", "/example/second.jpg", "--topic"],
            relativeTo: directory)
        #expect(command.topic == "Notes")
        #expect(command.files == ["/example/photo.jpg", "/example/second.jpg", "/example/--topic"])
        #expect(try SendCommand.parse(["--send", "photo.jpg"], relativeTo: directory).topic == nil)
        #expect(try SendCommand.parse(["--send"], relativeTo: directory).files.isEmpty)
    }

    @Test func aParentFolderAfterALinkIsTheOneOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("send-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("inner/nested"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link"), withDestinationURL: dir.appendingPathComponent("inner/nested"))
        for name in ["notes.txt", "inner/notes.txt"] { try Data(name.utf8).write(to: dir.appendingPathComponent(name)) }
        let file = try #require(try SendCommand.parse(["--send", "link/../notes.txt"], relativeTo: dir).files.first)
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "inner/notes.txt")
    }

    @Test func sendOptionErrorsMatchWindows() {
        #expect(throws: SendCommand.OptionError.missingTopic) {
            try SendCommand.parse(["--topic"], relativeTo: directory)
        }
        #expect(throws: SendCommand.OptionError.missingTopic) {
            try SendCommand.parse(["--topic", " "], relativeTo: directory)
        }
        #expect(throws: SendCommand.OptionError.topicWithoutSend) {
            try SendCommand.parse(["--topic", "Notes"], relativeTo: directory)
        }
        #expect(throws: SendCommand.OptionError.unknownOption) {
            try SendCommand.parse(["--unknown", "--send", "photo.jpg"], relativeTo: directory)
        }
    }

    @Test func topicsMatchEnabledNamesExactlyAndLabelsIgnoringCase() {
        let server = UUID()
        let named = TopicConfig(serverId: server, topic: "Notes", label: "Notes")
        let labelled = TopicConfig(serverId: server, topic: "work", label: "NOTES")
        let unnamed = TopicConfig(serverId: server, topic: "notes", label: "")
        var disabled = TopicConfig(serverId: server, topic: "Notes", label: "Notes")
        disabled.enabled = false
        var config = Config()
        config.topics = [disabled, named, labelled, unnamed]
        #expect(config.topicsCalled("Notes") == [named, labelled])
        #expect(config.topicsCalled("notes") == [named, labelled, unnamed])
        #expect(config.topicsCalled("WORK").isEmpty)
        #expect(config.topicsCalled("Untitled topic").isEmpty)
    }
}
