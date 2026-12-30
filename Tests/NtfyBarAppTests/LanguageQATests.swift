import Foundation
import XCTest
@testable import NtfyBarApp
@testable import NtfyBarCore

private let marker = "\u{25C6}译\u{25C6}"

/// A language in which every text of the app's catalogs is the English with a marker in front.
private func markerBundle(in dir: URL) throws -> Bundle {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let lproj = dir.appendingPathComponent("marker.lproj")
    try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
    for table in ["Localizable", "BundledPlugins"] {
        let data = try Data(contentsOf: repo.appendingPathComponent("Resources/\(table).xcstrings"))
        let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let keys = try XCTUnwrap(catalog["strings"] as? [String: Any]).keys
        let texts = Dictionary(uniqueKeysWithValues: keys.map { ($0, marker + $0) })
        try PropertyListSerialization.data(fromPropertyList: texts, format: .binary, options: 0)
            .write(to: lproj.appendingPathComponent("\(table).strings"))
    }
    return try XCTUnwrap(Bundle(url: lproj))
}

/// `value` without anything under an `untrusted` key.
private func trusted(_ value: Any) -> Any {
    if let o = value as? [String: Any] { return o.filter { $0.key != "untrusted" }.mapValues(trusted) }
    if let a = value as? [Any] { return a.map(trusted) }
    return value
}

final class LanguageQATests: QACase {
    @MainActor
    func test_ZH03_commandAnswersStayEnglishInAnyLanguage() async throws {
        let app = try QAApp(sandbox: sandbox, topics: ["Builds"])
        defer { app.close() }
        let before = (Texts.bundle, Texts.locale)
        (Texts.bundle, Texts.locale) = (try markerBundle(in: sandbox), Texts.locale(for: "zh-Hans"))
        defer { (Texts.bundle, Texts.locale) = before }
        XCTAssertEqual(localized("Open"), marker + "Open", "HARNESS: the marker language is not in use")

        let host = CommandLineHost(model: app.model)
        let rule = #"{"name":"Made-up","conditions":[{"providerId":"builtin.titleContains","params":{"needle":"Example"}}],"#
            + #""actions":[{"providerId":"builtin.runCommand","params":{"command":"EXAMPLE_COMMAND"}}]}"#
        let commands: [(args: [String], input: String?, exit: Int32, holds: String)] = [
            (["rules", "steps", "--json"], nil, 0, "Title contains"),
            (["rules", "steps"], nil, 0, "Title contains"),
            (["settings", "list"], nil, 0, "bellOpens"),
            (["settings", "list", "--json"], nil, 0, "bellOpens"),
            (["status"], nil, 0, "running"),
            (["status", "--json"], nil, 0, "running"),
            (["send", "--topic", "Builds", "--text", "-"], "made-up", 1, "Commands may not send"),
            (["rules", "add", "-", "--json"], rule, 0, "Saved switched off"),
        ]
        var log = ""
        for c in commands {
            guard case let .command(command) = CLI.parse(c.args) else { XCTFail("HARNESS: parse \(c.args)"); continue }
            let answer = await host.run(command, input: c.input)
            let text = answer.out + answer.err
            log += "$ ntfybar \(c.args.joined(separator: " ")) -> \(answer.exit)\n\(text.prefix(700))\n"
            XCTAssertEqual(answer.exit, c.exit, "HARNESS: \(c.args) \(answer.err)")
            XCTAssertTrue(text.contains(c.holds), "HARNESS: \(c.args) lacks \(c.holds)")
            var checked = text
            if command.json, let json = try? JSONSerialization.jsonObject(with: Data(answer.out.utf8)) {
                checked = String(decoding: try JSONSerialization.data(withJSONObject: trusted(json), options: [.sortedKeys]), as: UTF8.self) + answer.err
            }
            XCTAssertFalse(checked.contains(marker), "\(c.args) answers in the app's language")
        }
        evidence("then-answers.txt", log)
    }
}
