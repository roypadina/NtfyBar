import Foundation
import Testing
@testable import NtfyBarCore

@Suite("Run command output")
@MainActor
struct CommandOutputTests {
    let m = makeMessage(topicId: UUID(), title: "+1 555 0100", body: "Your code is 481516. {output}")
    let sms = CommandOutput(copy: true, title: "Code {output} copied", body: "{message}", emptyTitle: "{title}", emptyBody: "{message}")

    func run(_ code: Int32, _ out: String, timedOut: Bool = false) -> CommandResult {
        CommandResult(exitCode: code, timedOut: timedOut, stdout: out, stderr: "")
    }

    @Test func foundCopiesAndPostsTheOutputNotification() {
        let r = sms.result(of: run(0, "481516\n"), message: m, label: "SMS")
        #expect(r.copy == "481516")
        #expect(r.notification == NotificationText(title: "Code 481516 copied", body: "Your code is 481516. {output}"))
        var noCopy = sms
        noCopy.copy = false
        #expect(noCopy.result(of: run(0, "481516"), message: m, label: "SMS").copy == nil)
    }

    @Test func emptyOrFailedPostsTheEmptyNotificationAndCopiesNothing() {
        for r in [run(1, ""), run(0, "  \n"), run(2, "481516"), run(15, "481516", timedOut: true)] {
            let res = sms.result(of: r, message: m, label: "SMS")
            #expect(res.copy == nil)
            #expect(res.notification == NotificationText(title: "+1 555 0100", body: "Your code is 481516. {output}"))
        }
    }

    @Test func emptyTemplatesMeanSilent() {
        let quiet = CommandOutput(copy: true, title: "Code {output} copied")
        #expect(quiet.result(of: run(1, ""), message: m, label: "SMS") == .init(copy: nil, notification: nil))
        #expect(CommandOutput(copy: true).result(of: run(0, "42"), message: m, label: "SMS") == .init(copy: "42", notification: nil))
    }

    @Test func ruleParamsBecomeCommandOutputAndOldRulesStayPlain() throws {
        let json = #"""
        {"rules":[{"name":"Old","topicIds":[],"conditions":[{"providerId":"builtin.hasClick"}],
                   "actions":[{"providerId":"builtin.runCommand","params":{"command":"say hi"}}]},
                  {"name":"SMS code","conditions":[{"providerId":"builtin.hasClick"}],
                   "actions":[{"providerId":"builtin.runCommand","params":{"command":"~/Scripts/sms-code","notifyOnFailure":false,
                     "copyOutput":true,"outputTitle":"Code {output} copied","outputBody":"{message}","emptyTitle":"{title}",
                     "emptyBody":"{message}"}}]}]}
        """#
        let file = try ConfigStore.decoder.decode(RulesFile.self, from: Data(json.utf8))
        let registry = ProviderRegistry()
        let topic = TopicConfig(serverId: UUID(), topic: "ntfybar-9f3a1c7b2e", label: "SMS")
        let ctx = ProviderContext(message: m, topic: topic, config: Config())
        let old = try registry.run("builtin.runCommand", ctx, file.rules[0].actions[0].params).effects
        #expect(old == [.runCommand(CommandSettings(command: "say hi"), m, label: "SMS")])
        let new = try registry.run("builtin.runCommand", ctx, file.rules[1].actions[0].params).effects
        #expect(new == [.runCommand(CommandSettings(command: "~/Scripts/sms-code", notifyOnFailure: false), m, label: "SMS", output: sms)])
    }

    @Test func notifyOnFailureToggleShowsWhatTheRuleDoesWhenUnset() throws {
        let registry = ProviderRegistry()
        let spec = try #require(registry.descriptors["builtin.runCommand"]?.params.first { $0.key == "notifyOnFailure" })
        let topic = TopicConfig(serverId: UUID(), topic: "ntfybar-9f3a1c7b2e", label: "SMS")
        let ctx = ProviderContext(message: m, topic: topic, config: Config())
        for params: Params in [["command": .string("x")], ["command": .string("x"), "notifyOnFailure": .bool(false)],
                               ["command": .string("x"), "notifyOnFailure": .bool(true)]] {
            guard case let .runCommand(settings, _, _, _) = try registry.run("builtin.runCommand", ctx, params).effects.first else {
                Issue.record("no command"); continue
            }
            #expect(spec.bool(in: params) == settings.notifyOnFailure, "\(params)")
        }
        #expect(spec.bool(in: [:]))
        #expect(ParamSpec("copyOutput", "Copy", .bool).bool(in: [:]) == false)  // no declared default = off
    }

    @Test func outputArrivesFromARealCommandWithTheMessageOnStdinOnly() async {
        let topic = TopicConfig(serverId: UUID(), topic: "ntfybar-9f3a1c7b2e", label: "SMS")
        let hostile = makeMessage(topicId: topic.id, title: "x", body: "code 481516 $(echo 999999) `echo 777777`")
        let r = await CommandRunner.run(CommandSettings(command: "grep -oE '[0-9]{6}' | head -n1"), message: hostile, topic: topic)
        #expect(sms.result(of: r, message: hostile, label: "SMS").copy == "481516")
    }
}
