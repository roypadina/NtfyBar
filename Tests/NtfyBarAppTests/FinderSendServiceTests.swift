import AppKit
import Testing
@testable import NtfyBarApp

@MainActor
struct FinderSendServiceTests {
    @Test func finderPassesOnlyFileURLsAndReportsEmptySelections() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let file = URL(fileURLWithPath: "/example/photo.jpg")
        let web = try #require(URL(string: "https://example.invalid/photo.jpg"))
        var selections: [[URL]] = []
        let service = FinderSendService { selections.append($0) }
        var error: NSString?
        #expect(pb.writeObjects([file as NSURL, web as NSURL]))
        service.sendFiles(pb, userData: nil, error: &error)
        #expect(selections == [[file]])
        #expect(error == nil)
        pb.clearContents()
        service.sendFiles(pb, userData: nil, error: &error)
        #expect(selections == [[file]])
        #expect(error == "No files to send.")
    }

    @Test func packagedFinderServiceMatchesSelectorAndCatalog() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("Scripts/package_app.sh"), encoding: .utf8)
        let start = try #require(script.range(of: "<?xml"))
        let end = try #require(script.range(of: "</plist>"))
        let data = Data(script[start.lowerBound..<end.upperBound].utf8)
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let service = try #require((plist["NSServices"] as? [[String: Any]])?.first)
        let message = try #require(service["NSMessage"] as? String)
        #expect(message + ":userData:error:" == NSStringFromSelector(#selector(FinderSendService.sendFiles(_:userData:error:))))
        #expect(service["NSPortName"] as? String == plist["CFBundleName"] as? String)
        #expect(service["NSSendFileTypes"] as? [String] == ["public.item"])
        #expect(service["NSRequiredContext"] as? [String: String] == ["NSApplicationIdentifier": "com.apple.finder"])
        let title = try #require((service["NSMenuItem"] as? [String: String])?["default"])
        #expect(title == "Send with NtfyBar")
        let catalogData = try Data(contentsOf: root.appendingPathComponent("Resources/ServicesMenu.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: catalogData) as? [String: Any])
        #expect((catalog["strings"] as? [String: Any])?[title] != nil)
    }
}
