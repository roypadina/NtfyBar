import XCTest
@testable import NtfyBarCore

final class TopicsQATests: QACase {
    /// T-01: removing a topic switches off a rule limited to only that topic; it never widens it to every topic.
    func test_T01_removingTopicSwitchesOffOnlyRuleInsteadOfWidening() {
        let x = UUID(), y = UUID()
        let r1 = Rule(name: "r1", topicIds: [x])
        let r2 = Rule(name: "r2", topicIds: [x, y])
        let r3 = Rule(name: "r3", topicIds: [])
        let r4 = Rule(name: "r4", topicIds: [y])
        var rules = [r1, r2, r3, r4]
        RulesFile.detachTopic(x, from: &rules)
        XCTAssertFalse(rules[0].enabled, "r1 must be off")
        XCTAssertTrue(rules[0].topicIds.isEmpty)
        XCTAssertTrue(rules[1].enabled)
        XCTAssertEqual(rules[1].topicIds, [y])
        XCTAssertEqual(rules[2], r3)
        XCTAssertEqual(rules[3], r4)
    }
}
