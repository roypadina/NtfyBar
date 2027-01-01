import NtfyBarCore
import XCTest
@testable import NtfyBarApp

@MainActor
final class PluginNoticeHistoryTests: HistoryPopupCase {
    func testPluginCloseReplaceStaleAndFailure() throws {
        let id = "com.example.notice-test"
        let app = try QAApp(sandbox: sandbox, topics: ["Tests"]) {
            $0.topics[0].enabled = false
            $0.plugins.grants[id] = PluginGrant(permissions: ["ui"], source: "installed")
        }
        let restore = hidePanels()
        defer { restore(); app.close() }
        let folder = app.store.pluginsDirectory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest = """
            {"id":"\(id)","name":"Example","version":"1.0.0","description":"Example card","apiVersion":1,
             "entry":"main.js","files":["plugin.json","main.js"],"permissions":["ui"],"permissionReasons":{"ui":"Shows the test card."},
             "providers":[{"id":"\(id).show","kind":"action","name":"Show","description":"Show","function":"show"}]}
            """
        let js = """
            function show() {}
            function onPopupAction(ctx, button) {
                if (button === 'replace') return {popup: {title: 'New content'}};
                if (button === 'close') return {close: true};
                throw new Error('Synthetic error');
            }
            """
        try Data(manifest.utf8).write(to: folder.appendingPathComponent("plugin.json"))
        try Data(js.utf8).write(to: folder.appendingPathComponent("main.js"))
        app.engine.reloadPlugins()
        let package = try XCTUnwrap(app.engine.plugins.package(id))
        _ = try XCTUnwrap(app.engine.plugins.runtime(id), "\(package.state): \(package.errors)")
        let source = package.source.key
        let spec = try PopupSpec.parse(.object(["title": .string("Example")]))
        let cases = [("close", source, "acted/you/button", false), ("replace", source, "acted/you/button", true),
                     ("stale", "old", "closed/app", false), ("failure", source, "joined/app/buttonFailed", true)]
        for (button, origin, expected, visible) in cases {
            var message = app.add(button, store: false)
            message.ntfy.topic = app.topics[0].topic
            message.raw = String(decoding: try JSONEncoder().encode(message.ntfy), as: UTF8.self)
            XCTAssertEqual(app.engine.history.insert(message), .inserted)
            XCTAssertEqual(app.engine.history.message(topicId: message.topicId, id: message.ntfy.id)?.ntfy.topic, app.engine.config.topics[0].topic)
            let request = PluginPopupRequest(pluginId: id, source: origin, pluginName: "Example", spec: spec,
                                             topicId: message.topicId, messageId: message.ntfy.id, label: "Tests")
            let perform = app.model.performer.handle
            var prepared: PopupState?
            PopupPanel.show(request.content, style: .hairline, announce: false, prepare: { prepared = $0 }, perform: perform)
            let state = try XCTUnwrap(prepared)
            XCTAssertTrue(PopupPanel.isShowing(topicId: message.topicId, messageId: message.ntfy.id))
            perform(.init(id: button, label: button, action: .plugin(button)), state)
            XCTAssertEqual(stepWords(steps(message, in: app)), ["shown/app/popup", expected], button)
            XCTAssertEqual(PopupPanel.isShowing(topicId: message.topicId, messageId: message.ntfy.id), visible, button)
            if button == "replace" { XCTAssertEqual(state.content.title, "New content") }
            PopupPanel.dismissAll()
        }
    }
}
