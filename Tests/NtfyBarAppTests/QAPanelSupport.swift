import AppKit
import NtfyBarCore
import SwiftUI
import XCTest
@testable import NtfyBarApp

/// App-target QA support (H7, H10): state only in the sandbox, a server that cannot resolve, private pasteboard,
/// notification sink. The engine is never started; no window is ever shown or ordered front.
@MainActor
final class QAApp {
    let store: ConfigStore
    let model: AppModel
    let topics: [TopicConfig]
    let pasteboard = NSPasteboard.withUniqueName()
    let defaults: UserDefaults
    private let suite = "qa.\(UUID().uuidString)"
    private(set) var posted: [NotificationText] = []
    /// Old (no support card), and each added message is newer than the one before.
    private var time = Int64(Date().timeIntervalSince1970) - 100_000

    init(sandbox: URL, topics labels: [String] = ["Builds", "Home"], session: URLSession = .shared, configure: (inout Config) -> Void = { _ in }) throws {
        store = ConfigStore(directory: sandbox.appendingPathComponent("app-\(UUID().uuidString)"))
        try store.ensureDirectory()
        var config = Config()
        config.servers = [ServerConfig(url: "https://qa.invalid")]  // update/mute open streams
        config.topics = labels.map { TopicConfig(serverId: config.servers[0].id, topic: "ntfybar-qa-\($0.lowercased())", label: $0) }
        configure(&config)
        topics = config.topics
        try store.saveConfig(config)
        defaults = UserDefaults(suiteName: suite)!
        model = AppModel(engine: try Engine(store: store, session: session))
        model.notifier.sink = { [unowned self] in posted.append($0) }
        model.performer.pasteboard = pasteboard
    }

    func close() {
        model.engine.stop()
        defaults.removePersistentDomain(forName: suite)
        pasteboard.releaseGlobally()
    }

    var engine: Engine { model.engine }
    func clearPosted() { posted = [] }

    @discardableResult
    func add(_ id: String, topic: Int = 0, body: String? = nil, read: Bool = false, store: Bool = true) -> Message {
        time += 1
        let n = NtfyMessage(id: id, time: time, topic: "qa", title: "Title \(id)", message: body ?? "Body \(id)")
        let m = Message(topicId: topics[topic].id, ntfy: n, receivedAt: Date(), isCatchUp: false, read: read,
                        raw: String(decoding: try! JSONEncoder().encode(n), as: UTF8.self))
        if store {
            engine.history.insert(m)
            engine.refreshCounters()
        }
        return m
    }

    /// History's own query, as id -> read.
    var history: [String: Bool] { Dictionary(uniqueKeysWithValues: engine.history.recent(limit: 200).map { ($0.ntfy.id, $0.read) }) }
    func list() -> RecentList { RecentList(model: model, defaults: defaults) }
}

/// Says it is the key window without being shown.
private final class QAKeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

/// A view in a window that is never shown, and real key events sent to it.
@MainActor
final class QAHost {
    enum Key {
        case up, down, space, enter, c, r, capsR, backspace, forwardDelete
        var event: (code: UInt16, characters: String, flags: NSEvent.ModifierFlags) {
            switch self {
            case .up: (126, "\u{F700}", [.function, .numericPad])
            case .down: (125, "\u{F701}", [.function, .numericPad])
            case .space: (49, " ", [])
            case .enter: (36, "\r", [])
            case .c: (8, "c", [])
            case .r: (15, "r", [])
            case .capsR: (15, "R", [.capsLock])
            case .backspace: (51, "\u{7F}", [])
            case .forwardDelete: (117, "\u{F728}", [.function])
            }
        }
    }

    let window: NSWindow

    init(_ view: some View, size: CGSize) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        window = QAKeyWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        wait(0.4)
    }

    convenience init(panel list: RecentList) { self.init(RecentPanelView(list: list), size: RecentPanelView.size) }

    func wait(_ seconds: Double = 0.15) { runMainLoop(seconds) }

    func press(_ key: Key, adding flags: NSEvent.ModifierFlags = []) {
        let e = key.event
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: e.flags.union(flags), timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, characters: e.characters,
                                          charactersIgnoringModifiers: e.characters, isARepeat: false, keyCode: e.code)!)
        wait()
    }

    func close() { window.contentView = nil }
}

/// Lets a window work for `seconds`, or until `done`: that many 10 ms turns of the main loop, counted, because on a slow
/// machine one turn can take longer than the whole time and the work it leaves for the next one would never run.
@MainActor
func runMainLoop(_ seconds: Double, until done: () -> Bool = { false }) {
    for _ in 0..<Int((seconds * 100).rounded()) where !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

/// Polls on the main actor until `condition`, 5 s' worth of polls (counted, for the same reason).
@MainActor
func qaEventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<250 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
    return condition()
}
