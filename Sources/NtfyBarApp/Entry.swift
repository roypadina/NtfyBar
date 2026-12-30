import AppKit
import Darwin
import Foundation
import NtfyBarCore

/// Handles command-line flags before SwiftUI starts, so a render or a typo never launches the
/// full GUI (and never registers a login item). Single-dash args are AppKit defaults (`-NS…`).
@main
enum Entry {
    static let usage = """
        usage: NtfyBar [--render-settings <png> | --render-popup <png> | --render-panel <png> | --render-history <png> | --render-publish <png> | --render-popups <dir> | --render-menus <txt> | --render-guide [<dir>]]
               ntfybar --help
        """

    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let environment = ProcessInfo.processInfo.environment
        if environment["NTFYBAR_HOME"] != nil || URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent == "ntfybar"
            || args.first.map(CLI.recognizes) == true {
            CommandLineClient.run(args, environment: environment)
        }
        checkTestConfig(environment)
        if let flag = args.first(where: { $0.hasPrefix("--") }) {
            let path = args.drop(while: { $0 != flag }).dropFirst().first
            switch flag {
            case "--render-settings", "--render-popup", "--render-panel", "--render-history", "--render-publish", "--render-popups", "--render-menus":
                guard let path else { fail("missing output path for \(flag)") }
                exit(MainActor.assumeIsolated { Renderer.run(flag, to: URL(fileURLWithPath: path)) } ? 0 : 1)
            case "--render-guide":  // every Guide and What's New page, light and dark; default $RENDER_GUIDE or $TMPDIR/guide-renders/NtfyBar
                let dir = path ?? ProcessInfo.processInfo.environment["RENDER_GUIDE"] ?? NSTemporaryDirectory() + "guide-renders/NtfyBar"
                exit(MainActor.assumeIsolated { Renderer.renderGuide(to: URL(fileURLWithPath: dir, isDirectory: true)) } ? 0 : 1)
            default:
                fail("unknown option \(flag)")
            }
        }
        NtfyBarApp.main()
    }

    private static func checkTestConfig(_ environment: [String: String]) {
        if environment["NTFYBAR_TEST"] == "1", (environment["NTFYBAR_CONFIG_DIR"] ?? "").isEmpty {
            fail("NTFYBAR_TEST=1 needs NTFYBAR_CONFIG_DIR, so a test run never touches the real config")
        }
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("NtfyBar: \(message)\n\(usage)\n".utf8))
        exit(2)
    }
}
