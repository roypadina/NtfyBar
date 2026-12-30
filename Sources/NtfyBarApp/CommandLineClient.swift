import AppKit
import Darwin
import Foundation
import NtfyBarCore

enum CommandLineClient {
    static let bundleID = "com.padina.ntfybar"
    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.17.0" }
    private static let maxInput = 2_000_000

    static func run(_ args: [String], environment: [String: String]) -> Never {
        signal(SIGPIPE, SIG_IGN)
        let json = CLI.wantsJSON(args)
        do {
            if environment["NTFYBAR_TEST"] == "1", environment["NTFYBAR_HOME"] == nil,
               (environment["NTFYBAR_CONFIG_DIR"] ?? "").isEmpty {
                throw CLIProblem("usage", "NTFYBAR_TEST=1 needs NTFYBAR_HOME or NTFYBAR_CONFIG_DIR.", exit: 2)
            }
            let home = try testHome(environment)
            try reexecIfLinked(args)
            switch CLI.parse(args, version: version) {
            case .answer(let answer): finish(answer)
            case .command(let command):
                finish(try execute(command, args: args, home: home, environment: environment))
            }
        } catch let problem as CLIProblem {
            finish(CLI.failure(problem, json: json))
        } catch {
            finish(CLI.failure(CLIProblem("failed", "The command failed."), json: json))
        }
    }

    private static func testHome(_ environment: [String: String]) throws -> URL? {
        if let path = environment["NTFYBAR_HOME"] {
            if let real = realPath(path),
               [NSTemporaryDirectory(), "/private/tmp"].compactMap(realPath).contains(where: {
                   real.hasPrefix($0 + "/")
               }),
               (try? URL(fileURLWithPath: real).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                return URL(fileURLWithPath: real, isDirectory: true)
            }
            throw CLIProblem("usage", "NTFYBAR_HOME must be a folder inside the temporary directory.", exit: 2)
        }
        #if DEBUG
        throw CLIProblem("usage", "This debug command needs NTFYBAR_HOME.", exit: 2)
        #else
        return nil
        #endif
    }

    private static func reexecIfLinked(_ args: [String]) throws {
        var count: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &count)
        var executable = [CChar](repeating: 0, count: Int(count))
        guard _NSGetExecutablePath(&executable, &count) == 0 else { return }
        let original = String(cString: executable)
        // The second image starts by its canonical path, so this guard ends the re-exec.
        guard let real = realPath(original), real != original else { return }
        var argv = (["ntfybar"] + args).map { strdup($0) } + [nil]
        defer { for arg in argv { free(arg) } }
        _ = execv(real, &argv)
        throw CLIProblem("failed", "Couldn't run the NtfyBar program.")
    }

    private static func execute(_ command: Command, args: [String], home: URL?, environment: [String: String]) throws -> CLIAnswer {
        let directory = home ?? ConfigStore.defaultDirectory()
        let input = try readInput(command.needsInput)
        let forwarded = command.files.isEmpty ? args : command.arguments(withFiles: command.files.map(absoluteFile))
        let name = SendPort.name(environment: home.map { ["NTFYBAR_HOME": $0.path] } ?? environment)
        let canUseRealApp = home == nil && (environment["NTFYBAR_CONFIG_DIR"] ?? "").isEmpty
        let bundle = Bundle.main
        let launch: (() throws -> Void)? = canUseRealApp && command.mayStartApp && bundle.bundleIdentifier == bundleID ? {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-g", "-a", bundle.bundleURL.path, "--env", "NTFYBAR_SEND_LAUNCH=1"]
            process.environment = [:]
            try process.run()
        } : nil
        var answer = SendPort.send(forwarded, input: input, on: name, isRunning: {
            canUseRealApp && NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .contains { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        }, launch: launch)
        if answer.exit == 3, !command.needsApp {
            let state = try CLIState.saved(directory: directory, version: version)
            if case .answer(let saved) = CLI.run(command, input: input, state: state, context: CommandLineHost.context(directory: directory)) {
                answer = saved
            }
        }
        if answer.exit == 0, let path = command.writesFile {
            try export(Data(answer.out.utf8), path: path)
            answer.out = ""
        }
        return answer
    }

    private static func absoluteFile(_ path: String) -> String {
        let absolute = path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path
        // Keep the kernel's interpretation of a symlink followed by "..".
        if path.split(separator: "/").contains("..") { return realPath(absolute) ?? absolute }
        return URL(fileURLWithPath: absolute).path
    }

    static func realPath(_ path: String) -> String? {
        guard !path.isEmpty, !path.utf8.contains(0), let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func readInput(_ source: CLIInput?) throws -> String? {
        guard let source else { return nil }
        let fd: Int32
        switch source {
        case .file(let path):
            fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw CLIProblem("failed", "Couldn't read the input.") }
        case .stdin, .secret:
            fd = STDIN_FILENO
        }
        defer { if fd != STDIN_FILENO { close(fd) } }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 32_768)
        while true {
            let length = read(fd, &buffer, min(buffer.count, maxInput + 1 - data.count))
            if length == 0 { break }
            if length < 0, errno == EINTR { continue }
            guard length > 0 else { throw CLIProblem("failed", "Couldn't read the input.") }
            data.append(contentsOf: buffer.prefix(length))
            guard data.count <= maxInput else { throw CLIProblem("failed", "The input is too large") }
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw CLIProblem("invalid", "The input must be UTF-8.")
        }
        return text
    }

    private static func export(_ data: Data, path: String) throws {
        let problem = CLIProblem("failed", "Couldn't write the export. Use a new file.")
        guard let slash = path.lastIndex(of: "/") else { return try export(data, path: "./" + path) }
        let parent = path[..<slash].isEmpty ? "/" : String(path[..<slash])
        let name = String(path[path.index(after: slash)...])
        let directory = open(parent, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw problem }
        defer { close(directory) }
        let fd = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw problem }
        var created = stat()
        let identified = fstat(fd, &created) == 0
        let written = fchmod(fd, 0o600) == 0 && writeAll(data, fd: fd)
        guard close(fd) == 0, written else {
            var current = stat()
            if identified, fstatat(directory, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
               (created.st_dev, created.st_ino) == (current.st_dev, current.st_ino) {
                unlinkat(directory, name, 0)
            }
            throw problem
        }
    }

    private static func writeAll(_ data: Data, fd: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let begin = bytes.baseAddress else { return true }
            var position = 0
            while position < bytes.count {
                let count = write(fd, begin + position, bytes.count - position)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                position += count
            }
            return true
        }
    }

    private static func finish(_ answer: CLIAnswer) -> Never {
        for (text, fd) in [(answer.out, STDOUT_FILENO), (answer.err, STDERR_FILENO)] where !text.isEmpty {
            if !writeAll(Data(text.utf8), fd: fd), errno == EPIPE { exit(0) }
        }
        exit(answer.exit)
    }
}
