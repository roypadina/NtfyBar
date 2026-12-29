import Foundation

/// The app's shown texts. The English is written in the code and is the key; every other language is a column of `Resources/Localizable.xcstrings`,
/// which `Scripts/package_app.sh` compiles into the app. Without a compiled catalog (tests, `swift run`) the app is simply English.
public enum Texts {
    /// Where the translations are looked up: the app. Tests put a compiled language here.
    nonisolated(unsafe) public static var bundle = Bundle.main
    /// Formats the numbers in a text. English writes a count as plain digits (12345), as it always did.
    nonisolated(unsafe) public static var locale = locale(for: Bundle.main.preferredLocalizations.first ?? "en")

    public static func locale(for language: String) -> Locale { language.hasPrefix("en") ? Locale(identifier: "en_US_POSIX") : .current }
}

/// A shown text that a `String` holds: `localized("Copy Message")`. SwiftUI looks its own literals up by itself (`Text("Copy Message")`).
/// Never for anything stored, sent, logged or compared.
public func localized(_ text: String.LocalizationValue) -> String {
    String(localized: text, bundle: Texts.bundle, locale: Texts.locale)
}
