import NtfyBarCore
import XCTest
@testable import NtfyBarApp

final class PluginPopupActionTests: XCTestCase {
    @MainActor
    func testFailedPluginButtonShowsItsMarkWithoutHandlingTheMessage() throws {
        let store = ConfigStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let pluginId = "com.example.card"
        let folder = store.pluginsDirectory.appendingPathComponent(pluginId)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let manifest = """
            {"id":"\(pluginId)","name":"Example","version":"1.0.0","description":"Example card","apiVersion":1,
             "entry":"main.js","files":["plugin.json","main.js"],"permissions":[],
             "providers":[{"id":"\(pluginId).show","kind":"action","name":"Show","description":"Show","function":"show"}]}
            """
        try Data(manifest.utf8).write(to: folder.appendingPathComponent("plugin.json"))
        try Data("function show() {} function onPopupAction() { throw new Error('Failed'); }".utf8)
            .write(to: folder.appendingPathComponent("main.js"))

        var config = Config()
        let server = ServerConfig(url: "https://server.example")
        let topic = TopicConfig(serverId: server.id, topic: "ntfybar-example", label: "Example")
        config.servers = [server]
        config.topics = [topic]
        config.plugins.grants[pluginId] = PluginGrant(permissions: [], source: "installed")
        try store.saveConfig(config)
        let engine = try Engine(store: store)
        let model = AppModel(engine: engine)
        let raw = #"{"id":"message","time":1,"event":"message","topic":"ntfybar-example"}"#
        let ntfy = try JSONDecoder().decode(NtfyMessage.self, from: Data(raw.utf8))
        XCTAssertEqual(engine.history.insert(Message(topicId: topic.id, ntfy: ntfy, receivedAt: Date(), isCatchUp: false, raw: raw)), .inserted)
        let spec = try PopupSpec.parse(.object(["title": .string("Example")]))
        let request = PluginPopupRequest(pluginId: pluginId, source: engine.plugins.package(pluginId)?.source.key ?? "", pluginName: "Example", spec: spec, topicId: topic.id,
                                         messageId: ntfy.id, label: topic.displayLabel)
        let state = PopupState(request.content)
        model.pluginPopupAction("action", markID: "button", state: state, onHandled: { XCTFail("The button failed") })
        XCTAssertEqual(state.failed, "button")
        XCTAssertEqual(engine.history.message(topicId: topic.id, id: ntfy.id)?.read, false)
    }
}
