/// Updates.swift (Sparkle) stays out of the demo build: the app code it compiles only names these.
@MainActor enum Updates {
    static let controller: Void = ()
    static let menuTitle = "Check for Updates…"
    static func check() {}
}
