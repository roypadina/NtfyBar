import AppKit
import NtfyBarCore
import SwiftUI
import UserNotifications
import XCTest
@testable import NtfyBarApp

/// Dev-only: `SETTINGS_DUMP=<file> swift test --filter SettingsDumpTests`. Uses every switch, checkbox, pop-up, segment, stepper and field of the
/// Settings pages once, in windows that are never shown, and writes what each one changed in config.json, rules.json and the usage-data switch. The
/// same file from two versions = every setting still saves the same. Invented data in a throwaway folder; every request is refused before it leaves.
/// Run old and new in the same test runner, marked with the macOS 14 SDK (`vtool -set-build-version macos 14.0 14.0` on a copy of xctest): with a newer
/// mark SwiftUI's pop-ups and checkboxes are no AppKit controls and are missed. `SETTINGS_PAGE=<n>` is one page of the list.
/// An editor stores nothing before Save, so Return (its button's key) is pressed after each use.
@MainActor
final class SettingsDumpTests: XCTestCase {
    private struct Page {
        let name: String, editor: Bool
        var config: (inout Config) -> Void = { _ in }
        var model: @MainActor (AppModel) throws -> Void = { _ in }
        let view: @MainActor (AppModel) -> AnyView
    }

    private static let topics: @MainActor (AppModel) -> AnyView = { (m: AppModel) in AnyView(TopicsTab(model: m, engine: m.engine, edits: SettingsEdits())) }
    private static let servers: @MainActor (AppModel) -> AnyView = { (m: AppModel) in AnyView(ServersTab(engine: m.engine, edits: SettingsEdits())) }
    private static func plugins(_ section: String) -> @MainActor (AppModel) -> AnyView {
        { m in
            let edit = PluginsEdit()
            edit.section = section
            return AnyView(PluginsTab(model: m, engine: m.engine, edit: edit))
        }
    }

    private static let card = "com.ntfybar.alert-card"
    private static func allow(_ m: AppModel) throws { for p in m.engine.pluginPackages where p.manifest != nil { try m.engine.consent(to: p) } }

    private static let pages: [Page] = [
        Page(name: "General", editor: false) { m in AnyView(GeneralTab(model: m, engine: m.engine, notifier: m.notifier, edits: SettingsEdits())) },
        Page(name: "Topic, important plan, command", editor: true, view: topics),
        Page(name: "Topic, one plan", editor: true, config: { $0.topics.removeFirst(2) }, view: topics),
        Page(name: "Topic, custom per priority", editor: true, config: { c in
            for p in 1...5 { c.topics[0].alerts[String(p)] = AlertBand(show: .both, timeoutSec: [5, 10, 15, 20, 30][p - 1], sound: p == 3 ? nil : "Ping") }
            c.topics[0].runLatestHotkey = "ctrl+opt+k"
            c.topics[0].runLatestCommand = "~/bin/example"
        }, view: topics),
        Page(name: "Topic, plugin card", editor: true, model: { m in
            try allow(m)
            let id = m.engine.pluginPackages.first { $0.id == card }?.manifest?.providers.first?.id ?? ""
            try m.engine.update { $0.topics[0].popup.card = PluginCard(providerId: id) }
        }, view: topics),
        Page(name: "Server, no sign-in", editor: true, view: servers),
        Page(name: "Server, token", editor: true, config: { $0.servers.reverse() }, view: servers),
        Page(name: "Server, password", editor: true, config: { c in
            c.servers.reverse()
            c.servers[0].auth = .basic(user: "example", pass: "example")
        }, view: servers),
        Page(name: "Rule", editor: true) { m in AnyView(RulesTab(engine: m.engine, edits: SettingsEdits())) },
        Page(name: "Rule with every step", editor: true, model: { m in
            try allow(m)
            let registry = m.engine.dispatcher.rules.registry
            try m.engine.updateRules { rules in
                rules[0].conditions = registry.catalog(.condition).map { RuleStep($0.id) }
                rules[0].actions = registry.catalog(.action).map { RuleStep($0.id) }
            }
        }) { m in AnyView(RulesTab(engine: m.engine, edits: SettingsEdits())) },
        Page(name: "Plugins, allowed", editor: false, model: allow, view: plugins("installed")),
        Page(name: "Plugins, sources", editor: false, view: plugins("sources")),
    ]

    func testDump() throws {
        guard let file = ProcessInfo.processInfo.environment["SETTINGS_DUMP"] else { throw XCTSkip("SETTINGS_DUMP=<file>") }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let endpoint = UsageData.endpoint, usage = UsageData.enabled
        UsageData.endpoint = { "http://127.0.0.1:9" }  // shows the switch; XCTest never sends
        defer { (UsageData.endpoint, UsageData.enabled) = (endpoint, usage) }
        let refused = URLSessionConfiguration.ephemeral
        refused.protocolClasses = [Refuse.self]
        // macOS notifications need an app bundle, and xctest has none: messages to nil do nothing.
        let center = class_getClassMethod(UNUserNotificationCenter.self, #selector(UNUserNotificationCenter.current))!
        let real = method_setImplementation(center, imp_implementationWithBlock(noCenter))
        defer { method_setImplementation(center, real) }
        let only = ProcessInfo.processInfo.environment["SETTINGS_PAGE"].flatMap(Int.init)
        var lines: [String] = []
        for (i, page) in Self.pages.enumerated() where only == nil || only == i {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntfybar-dump-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = ConfigStore(directory: dir)
            try DemoData.write(to: store)
            var config = store.loadConfig()
            for i in config.servers.indices where config.servers[i].url.contains("ntfy.sh") { config.servers[i].url = "https://qa.invalid" }
            page.config(&config)
            try store.saveConfig(config)
            let bundled = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/BundledPlugins").standardizedFileURL
            let model = AppModel(engine: try Engine(store: store, session: URLSession(configuration: refused), bundledPlugins: bundled, appVersion: "9.9.9"))
            try page.model(model)
            lines.append("== \(page.name)")
            lines += use(page.view(model), editor: page.editor, skipFirst: page.name == "General", store: store)  // Open at Login is this Mac's
            model.engine.stop()
        }
        try (lines.joined(separator: "\n") + "\n").write(toFile: file, atomically: true, encoding: .utf8)
    }

    private func use(_ view: AnyView, editor: Bool, skipFirst: Bool, store: ConfigStore) -> [String] {
        var ids: [String: String] = [:]
        /// Everything stored, as path → value; ids made at random become #1, #2, …
        func stored() -> [String: String] {
            var out = skipFirst ? ["usage data": "\(UsageData.enabled)"] : [:]  // General's; the other pages may run beside it
            func flat(_ value: Any, _ path: String) {
                if let d = value as? [String: Any] { for k in d.keys.sorted() { flat(d[k]!, path + "." + k) } }
                else if let a = value as? [Any] { for (i, v) in a.enumerated() { flat(v, path + "[\(i)]") } }
                else {
                    var text = "\(value)"
                    if UUID(uuidString: text) != nil { ids[text] = ids[text] ?? "#\(ids.count + 1)"; text = ids[text]! }
                    out[path] = text
                }
            }
            for url in [store.configURL, store.rulesURL] {
                if let data = try? Data(contentsOf: url), let json = try? JSONSerialization.jsonObject(with: data) { flat(json, url.deletingPathExtension().lastPathComponent) }
            }
            return out
        }
        func wait(_ s: Double = 0.04) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

        let size = CGSize(width: 760, height: 4200)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        wait(0.6)

        func isCheck(_ c: NSControl) -> Bool { [.checkBox, .radioButton].contains((c as? NSButton)?.cell?.accessibilityRole()) }
        func controls() -> [NSControl] {
            func all(_ view: NSView) -> [NSControl] { view.subviews.flatMap { all($0) + [$0 as? NSControl].compactMap { $0 } } }
            return all(host).filter {
                ($0 is NSSwitch || $0 is NSPopUpButton || $0 is NSStepper || $0 is NSSegmentedControl || ($0 as? NSTextField)?.isEditable == true || isCheck($0))
                    && !$0.isHiddenOrHasHiddenAncestor
            }.sorted { a, b in
                let p = a.convert(a.bounds, to: nil), q = b.convert(b.bounds, to: nil)
                return abs(p.midY - q.midY) > 6 ? p.midY > q.midY : p.minX < q.minX
            }
        }
        var lines = stored().map { "  \($0) = \($1)" }.sorted()
        func changed(_ what: String, _ use: () -> Void) {
            let before = stored()
            use(); wait()
            if editor {
                window.makeFirstResponder(nil)
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    _ = window.performKeyEquivalent(with: NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                                           context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
                }
                wait()
            }
            let after = stored()
            let keys = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
            lines.append("  \(what): " + (keys.isEmpty ? "nothing" : keys.map { "\($0) \(before[$0] ?? "-") > \(after[$0] ?? "-")" }.joined(separator: ", ")))
        }
        var index = 0
        while index < controls().count {
            let control = controls()[index]
            index += 1
            if index == 1, skipFirst { lines.append("  open at login: not used"); continue }
            switch control {
            case _ where !control.isEnabled: lines.append("  disabled")
            case let menu as NSPopUpButton where menu.pullsDown && !NSStringFromClass(type(of: menu)).contains("PickerCurrentValueLabel"):
                lines.append("  a menu of actions")  // never used here
            case let menu as NSPopUpButton:
                // SwiftUI fills the menu when it is about to open; it is not opened here.
                let fill = NSSelectorFromString("popUpButtonCell:willShowMenu:")
                if let delegate = menu.menu?.delegate as? NSObject, delegate.responds(to: fill) { _ = delegate.perform(fill, with: menu.cell, with: menu.menu) }
                let titles = menu.itemArray.map(\.title), first = menu.indexOfSelectedItem
                lines.append("  pop-up of \(titles)")
                for item in titles.indices where item != first && !menu.itemArray[item].isSeparatorItem {
                    changed("pop-up \(titles[item])") { menu.menu?.performActionForItem(at: item) }
                    guard menu.window != nil, menu.numberOfItems == titles.count else { break }  // the page has other lines now
                }
                if first >= 0, menu.window != nil { changed("pop-up back") { menu.menu?.performActionForItem(at: first) } }
            case is NSSwitch:
                changed("switch") { control.performClick(nil) }
                if control.window != nil { changed("switch back") { control.performClick(nil) } }
            case let segments as NSSegmentedControl:
                let first = segments.selectedSegment
                for i in Array(0..<segments.segmentCount) + [first] where i >= 0 {
                    changed("segment \(segments.label(forSegment: i) ?? "")") { segments.selectedSegment = i; segments.sendAction(segments.action, to: segments.target) }
                }
            case let stepper as NSStepper:
                changed("up") { stepper.doubleValue += stepper.increment; stepper.sendAction(stepper.action, to: stepper.target) }
                changed("down") { stepper.doubleValue -= stepper.increment; stepper.sendAction(stepper.action, to: stepper.target) }
            case let button as NSButton:
                func click() {  // told to the view that holds it: the pointer stays where it is
                    var holder: NSView = button
                    while let up = holder.superview, !NSStringFromClass(type(of: holder)).contains("HostingView") { holder = up }
                    let at = button.convert(CGPoint(x: 8, y: button.bounds.midY), to: nil)
                    func event(_ type: NSEvent.EventType) -> NSEvent {
                        NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                    }
                    NSApp.postEvent(event(.leftMouseUp), atStart: true)  // ends a tracking loop, should a view start one
                    holder.mouseDown(with: event(.leftMouseDown)); wait()
                    holder.mouseUp(with: event(.leftMouseUp))
                }
                changed("switch") { click() }
                changed("switch back") { click() }
            case let field as NSTextField:
                let old = field.stringValue
                func type(_ text: String) {
                    window.makeFirstResponder(field)
                    (field.currentEditor() as? NSTextView)?.selectAll(nil)
                    (field.currentEditor() as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
                }
                let new = old.hasPrefix("http") ? "https://typed.example" : old.count == 5 && old.contains(":") ? "21:15" : "typed"
                changed("field \(field is NSSecureTextField ? "secret" : old)") { type(new) }
                if field.window != nil { changed("field back") { type(old) } }
                window.makeFirstResponder(nil)
            default: break
            }
        }
        window.contentView = nil
        return lines + ["  end"] + stored().map { "  \($0) = \($1)" }.sorted()
    }

    /// Refuses every request before it leaves the Mac.
    private final class Refuse: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
        override func stopLoading() {}
    }
}

private nonisolated(unsafe) let noCenter: @convention(block) (AnyObject) -> AnyObject? = { _ in nil }
