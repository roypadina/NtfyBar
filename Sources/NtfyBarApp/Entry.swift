import AppKit
import Foundation
import NtfyBarCore

/// Handles command-line flags before SwiftUI starts, so a render or a typo never launches the
/// full GUI (and never registers a login item). Single-dash args are AppKit defaults (`-NS…`).
@main
enum Entry {
    static let usage = """
        usage: NtfyBar [--render-settings <png> | --render-popup <png> | --render-panel <png> | --render-history <png> | --render-publish <png> | --render-popups <dir> | --render-menus <txt> | --render-guide [<dir>]]
               NtfyBar [--topic <label or name>] --send <file>…
        """

    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let environment = ProcessInfo.processInfo.environment
        if let flag = args.first(where: { $0.hasPrefix("--") }) {
            let path = args.drop(while: { $0 != flag }).dropFirst().first
            switch flag {
            case "--render-settings", "--render-popup", "--render-panel", "--render-history", "--render-publish", "--render-popups", "--render-menus":
                guard let path else { fail("missing output path for \(flag)") }
                exit(MainActor.assumeIsolated { Renderer.run(flag, to: URL(fileURLWithPath: path)) } ? 0 : 1)
            case "--render-guide":  // every Guide and What's New page, light and dark; default $RENDER_GUIDE or $TMPDIR/guide-renders/NtfyBar
                let dir = path ?? ProcessInfo.processInfo.environment["RENDER_GUIDE"] ?? NSTemporaryDirectory() + "guide-renders/NtfyBar"
                exit(MainActor.assumeIsolated { Renderer.renderGuide(to: URL(fileURLWithPath: dir, isDirectory: true)) } ? 0 : 1)
            case "--help":
                print(usage)
                exit(0)
            case "--topic", "--send":
                checkTestConfig(environment)
                runSend(args, environment: environment)
            default:
                fail("unknown option \(flag)")
            }
        }
        checkTestConfig(environment)
        NtfyBarApp.main()
    }

    private static func checkTestConfig(_ environment: [String: String]) {
        if environment["NTFYBAR_TEST"] == "1", (environment["NTFYBAR_CONFIG_DIR"] ?? "").isEmpty {
            fail("NTFYBAR_TEST=1 needs NTFYBAR_CONFIG_DIR, so a test run never touches the real config")
        }
    }

    private static func runSend(_ args: [String], environment: [String: String]) -> Never {
        let command: SendCommand
        do {
            let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            command = try SendCommand.parse(args, relativeTo: directory)
        } catch SendCommand.OptionError.missingTopic {
            fail(localized("--topic needs a topic."))
        } catch SendCommand.OptionError.topicWithoutSend {
            fail(localized("--topic belongs before --send."))
        } catch {
            fail(localized("Unknown start option."))
        }
        guard let id = Bundle.main.bundleIdentifier else {
            print(localized("Run --send from the NtfyBar app bundle."))
            exit(1)
        }
        let result = SendPort.send(command, on: SendPort.name(bundleIdentifier: id, environment: environment)) {
            if (environment["NTFYBAR_CONFIG_DIR"] ?? "").isEmpty,
               NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
                return
            }
            try sendLaunch(bundleURL: Bundle.main.bundleURL, environment: environment).run()
        }
        print(result.text)
        exit(result.ok ? 0 : 1)
    }

    static func sendLaunch(bundleURL: URL, environment: [String: String]) -> Process {
        var args = ["-g", "-a", bundleURL.path, "--env", "NTFYBAR_SEND_LAUNCH=1"]
        if let config = environment["NTFYBAR_CONFIG_DIR"], !config.isEmpty {
            args += ["-n", "--env", "NTFYBAR_CONFIG_DIR=" + URL(fileURLWithPath: config).standardizedFileURL.path]
        }
        if environment["NTFYBAR_TEST"] == "1" { args += ["--env", "NTFYBAR_TEST=1"] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = args
        process.environment = [:]
        return process
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("NtfyBar: \(message)\n\(usage)\n".utf8))
        exit(2)
    }
}
