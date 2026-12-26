import NtfyBarCore
import SwiftUI
import XCTest
@testable import NtfyBarApp

/// The Settings window keeps what its pages were in the middle of. No window opens.
@MainActor
final class SettingsWindowTests: XCTestCase {
    /// The sidebar builds a page anew each time it opens: an unsaved edit must still be there.
    func testUnsavedEditOutlivesALookAtAnotherPage() {
        let edits = SettingsEdits(), a = TopicConfig(serverId: UUID(), topic: "example-a", label: "A"), b = TopicConfig(serverId: UUID(), topic: "example-b", label: "B")
        edits.topic(a.id) { TopicEdit(a) }.draft.label = "Unsaved"
        XCTAssertEqual(edits.topic(a.id) { TopicEdit(a) }.draft.label, "Unsaved")
        XCTAssertEqual(edits.topic(b.id) { TopicEdit(b) }.draft.label, "B")
        XCTAssertEqual(edits.topic(a.id) { TopicEdit(a) }.draft.label, "A", "another item in the list drops the edit, as before")
    }

    func testEditStartsFromWhatIsStored() {
        var topic = TopicConfig(serverId: UUID(), topic: "example", label: "A")
        XCTAssertFalse(TopicEdit(topic).commandOn)
        topic.command = CommandSettings(command: "true")
        XCTAssertTrue(TopicEdit(topic).commandOn)
        XCTAssertEqual(TopicEdit(topic).mode, topic.planShape)

        let basic = ServerEdit(ServerConfig(url: "https://ntfy.example.com", auth: .basic(user: "example", pass: "secret")))
        XCTAssertEqual([basic.authType, basic.user, basic.pass, basic.token], ["basic", "example", "secret", ""])
        let token = ServerEdit(ServerConfig(url: "https://ntfy.example.com", auth: .token("tk_example")))
        XCTAssertEqual([token.authType, token.user, token.pass, token.token], ["token", "", "", "tk_example"])
    }

    /// `settingsTab` keeps its old values, and the sidebar tells pages apart by name.
    func testPagesKeepTheirNames() {
        XCTAssertEqual(SettingsPane.allCases.map(\.rawValue), ["general", "topics", "servers", "rules", "plugins", "about"])
        XCTAssertEqual(SettingsPane.allCases.map(\.label), ["General", "Topics", "Servers", "Rules", "Plugins", "About"])
        XCTAssertEqual(SettingsRoot.pageKey, "settingsTab")
    }
}
