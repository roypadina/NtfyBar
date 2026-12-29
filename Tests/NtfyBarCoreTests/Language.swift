import Foundation
import NtfyBarCore

/// Runs `body` as if the app were shown in another language: `texts` are its translations (English: shown text).
/// Only `localized(…)` follows; SwiftUI literals always ask the test runner's own bundle.
func withLanguage<T>(_ texts: [String: String], _ body: () throws -> T) throws -> T {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lang-\(UUID().uuidString).lproj")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: texts, format: .binary, options: 0).write(to: dir.appendingPathComponent("Localizable.strings"))
    defer { try? FileManager.default.removeItem(at: dir) }
    return try withLanguage(Bundle(url: dir)!, body)
}

func withLanguage<T>(_ language: Bundle, _ body: () throws -> T) rethrows -> T {
    let before = (Texts.bundle, Texts.locale)
    (Texts.bundle, Texts.locale) = (language, Texts.locale(for: "zh-Hans"))
    defer { (Texts.bundle, Texts.locale) = before }
    return try body()
}
