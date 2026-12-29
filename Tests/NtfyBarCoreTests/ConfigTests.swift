import Foundation
import Testing
@testable import NtfyBarCore

@Suite("Config")
struct ConfigTests {
    @Test func partialFileKeepsEveryOtherDefault() throws {
        let json = #"{"quietHours":{"start":"21:30"},"topics":[{"topic":"ntfybar-9f3a1c7b2e","label":"Builds","notify":"yes"}]}"#
        let c = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
        #expect(c.quietHours.start == "21:30")
        #expect(c.quietHours.end == "09:00")
        #expect(c.quietHours.maxPriority == 4)
        #expect(c.servers.count == 1)
        #expect(c.topics.count == 1)
        #expect(c.topics[0].label == "Builds")
        #expect(c.topics[0].band(3).show == .notification)  // wrong type → default, not a failed decode
        #expect(c.topics[0].band(3).timeoutSec == 20)
        #expect(c.topics[0].retention == Retention(count: 500, days: 30))
    }

    @Test func roundTripsAuthVariants() throws {
        var c = Config()
        c.servers = [ServerConfig(url: "https://a.example", auth: .basic(user: "u", pass: "p")),
                     ServerConfig(url: "https://b.example", auth: .token("tk_x")),
                     ServerConfig(url: "https://c.example")]
        c.pausedUntil = Date(timeIntervalSince1970: 1_800_000_000)
        let data = try ConfigStore.encoder.encode(c)
        let back = try ConfigStore.decoder.decode(Config.self, from: data)
        #expect(back == c)
        #expect(String(decoding: data, as: UTF8.self).contains(#""type" : "basic""#))
    }

    @Test func unknownAuthTypeFallsBackToNone() throws {
        let s = try JSONDecoder().decode(ServerConfig.self, from: Data(#"{"url":"https://x.example","auth":{"type":"oauth"}}"#.utf8))
        #expect(s.auth == .none)
    }

    @Test func authHeaders() {
        #expect(ServerAuth.none.headerValue == nil)
        #expect(ServerAuth.basic(user: "testuser", pass: "fakepassword").headerValue == "Basic dGVzdHVzZXI6ZmFrZXBhc3N3b3Jk")
        #expect(ServerAuth.token("tk_abc").headerValue == "Bearer tk_abc")
        #expect(ServerAuth.token("").headerValue == nil)
    }

    @Test(arguments: ["ntfybar-9f3a1c7b2e", "a", "A_b-9", String(repeating: "x", count: 64)])
    func validTopicNames(_ name: String) { #expect(TopicConfig.isValidTopicName(name)) }

    @Test(arguments: ["", "a,b", "a/b", "a?b", "a b", "ä", String(repeating: "x", count: 65), "a\n"])
    func invalidTopicNames(_ name: String) { #expect(!TopicConfig.isValidTopicName(name)) }

    @Test func serverURLValidation() {
        #expect(ServerConfig.validatedURL("https://ntfy.sh/")?.absoluteString == "https://ntfy.sh")
        #expect(ServerConfig.validatedURL("http://192.168.1.5:8080")?.absoluteString == "http://192.168.1.5:8080")
        #expect(ServerConfig.validatedURL("https://ntfy.example/sub")?.absoluteString == "https://ntfy.example/sub")
        #expect(ServerConfig.validatedURL("ftp://ntfy.sh") == nil)
        #expect(ServerConfig.validatedURL("https://user:pw@ntfy.sh") == nil)
        #expect(ServerConfig.validatedURL("https://ntfy.sh?x=1") == nil)
        #expect(ServerConfig.validatedURL("https://ntfy.sh#frag") == nil)
        #expect(ServerConfig.validatedURL("ntfy.sh") == nil)
        #expect(ServerConfig.validatedURL("") == nil)
    }

    @Test func storeWritesMode600InMode700Dir() throws {
        let dir = tempDir().appendingPathComponent("cfg")
        let store = ConfigStore(directory: dir)
        var c = Config()
        c.topics = [TopicConfig(serverId: c.servers[0].id, topic: "ntfybar-9f3a1c7b2e", label: "Demo")]
        try store.saveConfig(c)
        let fileMode = try FileManager.default.attributesOfItem(atPath: store.configURL.path)[.posixPermissions] as? Int
        let dirMode = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
        #expect(fileMode == 0o600)
        #expect(dirMode == 0o700)
        #expect(store.loadConfig() == c)
    }

    @Test func corruptFileIsMovedAsideNotOverwritten() throws {
        let dir = tempDir()
        let store = ConfigStore(directory: dir)
        try Data("{ not json".utf8).write(to: store.configURL)
        let loaded = store.loadConfig()
        #expect(loaded.topics.isEmpty && loaded.servers.count == 1, "falls back to defaults")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(!files.contains("config.json"))
        #expect(files.contains { $0.hasPrefix("config.corrupt-") })
    }

    @Test func envOverridesDirectory() {
        setenv("NTFYBAR_CONFIG_DIR", "/tmp/ntfybar-env-test", 1)
        defer { unsetenv("NTFYBAR_CONFIG_DIR") }
        #expect(ConfigStore.defaultDirectory().path == "/tmp/ntfybar-env-test")
    }

    @Test(arguments: [#""#, #""url":null,"#, #""url":7,"#]) func anEntryWithoutAnAddressConnectsNowhere(url: String) throws {
        let json = #"{\#(url)"auth":{"type":"token","token":"tk_example"}}"#
        let server = try ConfigStore.decoder.decode(ServerConfig.self, from: Data(json.utf8))
        #expect(server.baseURL == nil)
        #expect(server.authorizationHeader() == nil)
    }

    @Test func loginOriginRoundTripsForIPv6() throws {
        let server = ServerConfig(url: "http://[::1]:8080", auth: .token("tk_example"))
        let restored = try ConfigStore.decoder.decode(ServerConfig.self, from: ConfigStore.encoder.encode(server))
        #expect(restored == server)
        #expect(restored.authorizationHeader(for: URL(string: "http://[::1]:8080/file")!) == "Bearer tk_example")
    }

    @Test func unboundLoginStaysUnboundWhenAnInvalidAddressIsCorrected() throws {
        let server = ServerConfig(url: "invalid", auth: .token("tk_example"))
        let json = String(decoding: try ConfigStore.encoder.encode(server), as: UTF8.self)
            .replacingOccurrences(of: #""invalid""#, with: #""https://settings.example""#)
        let corrected = try ConfigStore.decoder.decode(ServerConfig.self, from: Data(json.utf8))
        #expect(corrected.needsSignIn)
        #expect(corrected.authorizationHeader() == nil)
    }

    @Test func pause() {
        var c = Config()
        let now = Date()
        #expect(!c.isPaused(at: now))
        c.pausedUntil = now.addingTimeInterval(60)
        #expect(c.isPaused(at: now))
        c.pausedUntil = .distantFuture
        #expect(c.isPaused(at: now))
        c.pausedUntil = now.addingTimeInterval(-1)
        #expect(!c.isPaused(at: now))
    }

    // MARK: 1.4 plans

    func topic(_ json: String) throws -> TopicConfig {
        try JSONDecoder().decode(TopicConfig.self, from: Data(json.utf8))
    }

    @Test func legacyTopicExpandsIntoFiveBands() throws {
        let t = try topic(#"{"notify":true,"popup":{"enabled":true,"timeoutSec":20,"stickyForUrgent":true,"soundByPriority":{"5":"Basso","4":"Glass"},"level":"overFullScreen","position":"topRight","showCopy":false,"showOpen":false}}"#)
        #expect(t.band(5) == AlertBand(show: .both, timeoutSec: 0, sound: "Basso"))
        #expect(t.band(4) == AlertBand(show: .both, timeoutSec: 20, sound: "Glass"))
        for p in 1...3 { #expect(t.band(p) == AlertBand(show: .both, timeoutSec: 20, sound: nil)) }
        #expect(t.popup.level == .overFullScreen && t.popup.position == .topRight && !t.popup.showCopy && !t.popup.showOpen)
        #expect(t.popup.card == nil)
    }

    @Test func legacySoundOverrideWinsOnEveryBand() throws {
        let t = try topic(#"{"notify":true,"soundOverride":"Ping","popup":{"enabled":true}}"#)
        for p in 1...5 { #expect(t.band(p).sound == "Ping") }
        let off = try topic(#"{"notify":true,"soundOverride":"Ping"}"#)
        for p in 1...5 { #expect(off.band(p) == AlertBand(show: .notification, timeoutSec: p == 5 ? 0 : 20, sound: "Ping")) }
    }

    @Test func legacyPopupOffMeansNoPopupSound() throws {
        let t = try topic(#"{"notify":true,"popup":{"enabled":false,"soundByPriority":{"5":"Basso"}}}"#)
        for p in 1...5 { #expect(t.band(p).show == .notification && t.band(p).sound == nil) }
    }

    @Test func legacyNotifyOffPopupOffIsNothing() throws {
        let t = try topic(#"{"notify":false}"#)
        for p in 1...5 { #expect(t.band(p).show == .nothing) }
        #expect(!t.notifiesSomewhere && !t.popsUpSomewhere)
    }

    @Test func newShapeRoundTrips() throws {
        var c = Config()
        var t = TopicConfig(serverId: c.servers[0].id, topic: "ntfybar-9f3a1c7b2e", label: "NAS")
        t.alerts["5"] = AlertBand(show: .popup, timeoutSec: 0, sound: "Basso")
        t.alerts["1"] = AlertBand(show: .nothing)
        t.popup.position = .topRight
        t.popup.card = PluginCard(providerId: "com.example.card", params: ["snoozeMin": .number(10)])
        c.topics = [t]
        let data = try ConfigStore.encoder.encode(c)
        #expect(try ConfigStore.decoder.decode(Config.self, from: data) == c)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["schemaVersion"] as? Int == 2)
        let topic = try #require((json["topics"] as? [[String: Any]])?.first)
        #expect(topic["notify"] == nil && topic["soundOverride"] == nil)
        let popup = try #require(topic["popup"] as? [String: Any])
        for gone in ["enabled", "timeoutSec", "stickyForUrgent", "soundByPriority"] { #expect(popup[gone] == nil, "\(gone)") }
        #expect((topic["alerts"] as? [String: Any])?.count == 5)
    }

    @Test func missingBandKeysAreFilled() throws {
        let t = try topic(#"{"alerts":{"5":{"show":"popup","timeoutSec":0}}}"#)
        #expect(t.alerts.count == 5)
        #expect(t.band(5) == AlertBand(show: .popup, timeoutSec: 0))
        #expect(t.band(2) == AlertBand())
    }

    @Test func unknownBandKeysDropped() throws {
        let t = try topic(#"{"alerts":{"0":{"show":"popup"},"6":{"show":"popup"},"urgent":{"show":"popup"},"3":{"show":"nothing"}}}"#)
        #expect(Set(t.alerts.keys) == ["1", "2", "3", "4", "5"])
        #expect(t.band(3).show == .nothing && !t.popsUpSomewhere)
    }

    @Test func emptySoundIsNil() throws {
        #expect(try topic(#"{"alerts":{"4":{"show":"both","sound":""}}}"#).band(4).sound == nil)
        #expect(try topic(#"{"notify":true,"soundOverride":"","popup":{"enabled":true}}"#).band(5).sound == nil)
    }

    // MARK: plan shape

    func bands(_ b: (Int) -> AlertBand) -> TopicConfig {
        var t = TopicConfig(serverId: UUID(), topic: "ntfybar-9f3a1c7b2e", label: "T")
        for p in 1...5 { t.alerts[String(p)] = b(p) }
        return t
    }

    @Test func planShapeIgnoresTimeoutWithoutPopup() throws {
        let t = try topic(#"{"notify":true}"#)
        #expect(t.band(5) != t.band(3))  // urgent's timeout 0 is noise without a popup
        #expect(t.planShape == .same)
    }

    @Test func planShapeTwoGroups() {
        let nas = bands { $0 >= 4 ? AlertBand(show: .popup, timeoutSec: 0, sound: "Basso") : AlertBand(show: .popup, timeoutSec: 10) }
        #expect(nas.planShape == .important(minPriority: 4))
        let github = bands { $0 == 5 ? AlertBand(show: .popup, timeoutSec: 0) : AlertBand(show: .popup, timeoutSec: 10) }
        #expect(github.planShape == .important(minPriority: 5))
    }

    @Test func planShapeCustom() {
        let pair = bands { AlertBand(show: .popup, timeoutSec: 0, sound: ["5": "Basso", "4": "Glass"][String($0)]) }
        #expect(pair.planShape == .custom)
        let fromThree = bands { $0 >= 3 ? AlertBand(show: .popup, timeoutSec: 0) : AlertBand(show: .popup, timeoutSec: 10) }
        #expect(fromThree.planShape == .custom)
    }

    @Test func effectiveKeepsSoundForNothing() {
        #expect(AlertBand(show: .nothing, sound: "Basso").effective.sound == "Basso")
        #expect(AlertBand(show: .nothing, timeoutSec: 30).effective.timeoutSec == 0)
    }

    @Test func schemaVersionDefaultsToOneWhenAbsent() throws {
        #expect(try JSONDecoder().decode(Config.self, from: Data("{}".utf8)).schemaVersion == 1)
        #expect(Config().schemaVersion == 2)
    }
}

@Suite("SafeOpen")
struct SafeOpenTests {
    @Test(arguments: ["https://example.com/x", "http://192.168.1.5:8080/a?b=c"])
    func allows(_ s: String) { #expect(SafeOpen.url(s) != nil) }

    @Test(arguments: ["file:///etc/passwd", "javascript:alert(1)", "shortcuts://run-shortcut?name=x",
                      "x-apple.systempreferences:com.apple.preference.security", "ftp://x.example", "https://", "", "  "])
    func rejects(_ s: String) { #expect(SafeOpen.url(s) == nil) }
}

@Suite("Popup styles config")
struct AlertStylesConfigTests {
    @Test func defaultToTheLadder() throws {
        let c = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        #expect(PopupUrgency.allCases.map(c.alertStyle(for:)) == [.thread, .thread, .hairline, .hairline])
    }

    @Test func decodeLeniently() throws {
        let json = #"{"alertStyles":{"low":"hairline","default":"classic","bogus":"capsule","urgent":"capsule"}}"#
        let c = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
        #expect(PopupUrgency.allCases.map(c.alertStyle(for:)) == [.hairline, .thread, .hairline, .capsule])
        #expect(c.alertStyles.count == 2)
    }

    @Test func wrongTypeKeepsTheRestOfTheConfig() throws {
        let c = try JSONDecoder().decode(Config.self, from: Data(#"{"alertStyles":"island","launchAtLogin":false}"#.utf8))
        #expect(c.alertStyles.isEmpty)
        #expect(c.launchAtLogin == false)
    }

    @Test func roundTripAsAnObject() throws {
        var c = Config()
        c.alertStyles = [.normal: .island, .urgent: .capsule]
        let data = try ConfigStore.encoder.encode(c)
        #expect(try ConfigStore.decoder.decode(Config.self, from: data) == c)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(#""alertStyles" : {"#))
        #expect(text.contains(#""default" : "island""#))
    }

    @Test func groupRows_defaultUnknownAndRoundTrip() throws {
        #expect(try JSONDecoder().decode(Config.self, from: Data("{}".utf8)).groupRows == .clickToExpand)
        let bad = try JSONDecoder().decode(Config.self, from: Data(#"{"groupRows":"sideways","launchAtLogin":false}"#.utf8))
        #expect(bad.groupRows == .clickToExpand)
        #expect(bad.launchAtLogin == false)
        var c = Config()
        c.groupRows = .alwaysExpanded
        let data = try ConfigStore.encoder.encode(c)
        #expect(try ConfigStore.decoder.decode(Config.self, from: data).groupRows == .alwaysExpanded)
    }

    @Test func bellOpens_defaultUnknownAndRoundTrip() throws {
        #expect(try JSONDecoder().decode(Config.self, from: Data("{}".utf8)).bellOpens == .panel)
        #expect(try JSONDecoder().decode(Config.self, from: Data(#"{"bellOpens":"sideways"}"#.utf8)).bellOpens == .panel)
        #expect(try JSONDecoder().decode(Config.self, from: Data(#"{"bellOpens":"menu"}"#.utf8)).bellOpens == .menu, "set from outside")
        var c = Config()
        c.bellOpens = .menu
        #expect(try ConfigStore.decoder.decode(Config.self, from: ConfigStore.encoder.encode(c)).bellOpens == .menu)
    }

    @Test func bellOpens_theOtherOneOnARightClick() {
        #expect(BellOpens.panel.opened(secondary: false) == .panel)
        #expect(BellOpens.panel.opened(secondary: true) == .menu)
        #expect(BellOpens.menu.opened(secondary: false) == .menu)
        #expect(BellOpens.menu.opened(secondary: true) == .panel)
    }

    @Test func muteAndPanel_defaultsAndRoundTrip() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var t = try JSONDecoder().decode(TopicConfig.self, from: Data("{}".utf8))
        #expect(t.inPanel, "a topic from before is listed")
        #expect(!t.isMuted(at: now))
        t.mutedUntil = now.addingTimeInterval(60)
        t.inPanel = false
        let back = try ConfigStore.decoder.decode(TopicConfig.self, from: ConfigStore.encoder.encode(t))
        #expect(!back.inPanel)
        #expect(back.isMuted(at: now))
        #expect(!back.isMuted(at: now.addingTimeInterval(61)), "over by itself")
        t.mutedUntil = .distantFuture
        #expect(try ConfigStore.decoder.decode(TopicConfig.self, from: ConfigStore.encoder.encode(t)).isMuted(at: now.addingTimeInterval(1e9)))
    }
}
