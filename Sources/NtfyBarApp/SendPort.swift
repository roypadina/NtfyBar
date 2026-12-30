import CoreFoundation
import CryptoKit
import Foundation
import NtfyBarCore

@MainActor
final class SendPort {
    nonisolated static let submit: Int32 = 3
    nonisolated static let poll: Int32 = 4
    private nonisolated static let maxBytes = 4_000_000

    struct Request: Codable, Sendable {
        var v = 1
        let id: UUID
        let args: [String]
        let input: String?
        let expires: Date

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(v, forKey: .v)
            try values.encode(id, forKey: .id)
            try values.encode(args, forKey: .args)
            try values.encode(input, forKey: .input)
            try values.encode(expires, forKey: .expires)
        }
    }

    enum Reply: Codable, Equatable, Sendable {
        case accepted(Int), starting, pending, forgotten, finished(CLIAnswer)
    }

    private struct Version: Decodable { let v: Int }

    private struct Ticket {
        let id: UUID
        var reply: Reply = .pending
        var finishedAt: Date?
    }

    private let now: () -> Date
    private let ready: () -> Bool
    private let run: (Command, String?) async -> CLIAnswer
    private var local: CFMessagePort?
    private var nextTicket = 0
    private var ids: [UUID: Int] = [:]
    private var tickets: [Int: Ticket] = [:]
    private var completed: [Int] = []

    init?(name: String, now: @escaping () -> Date = { Date() }, ready: @escaping () -> Bool = { true },
          run: @escaping (Command, String?) async -> CLIAnswer) {
        self.now = now
        self.ready = ready
        self.run = run
        var context = CFMessagePortContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        var unused = DarwinBoolean(false)
        guard let port = CFMessagePortCreateLocal(nil, name as CFString, { _, code, data, context in
            guard let context else { return nil }
            return MainActor.assumeIsolated {
                let server = Unmanaged<SendPort>.fromOpaque(context).takeUnretainedValue()
                let reply = server.receive(code, data: data)
                let encoder = JSONEncoder()
                let response: Data?
                if case .finished(let answer) = reply { response = try? encoder.encode(answer) }
                else { response = try? encoder.encode(reply) }
                return response.map { Unmanaged.passRetained($0 as CFData) }
            }
        }, &context, &unused), !unused.boolValue else { return nil }
        guard let source = CFMessagePortCreateRunLoopSource(nil, port, 0) else {
            CFMessagePortInvalidate(port)
            return nil
        }
        local = port
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    deinit {
        if let local { CFMessagePortInvalidate(local) }
    }

    func stop() {
        if let local { CFMessagePortInvalidate(local) }
        local = nil
    }

    private func prune() {
        let threshold = now().addingTimeInterval(-600)
        while let first = completed.first,
              completed.count > 50 || (tickets[first]?.finishedAt ?? .distantPast) <= threshold {
            completed.removeFirst()
            if let ticket = tickets.removeValue(forKey: first) { ids[ticket.id] = nil }
        }
    }

    private func receive(_ code: Int32, data: CFData?) -> Reply {
        let invalid = Reply.finished(Self.failure("failed", "Invalid command request.", json: false))
        guard let data else { return invalid }
        guard CFDataGetLength(data) <= Self.maxBytes else {
            return .finished(Self.failure("failed", "The input is too large", json: false))
        }
        prune()
        let decoder = JSONDecoder()
        let bytes = data as Data
        switch code {
        case Self.submit:
            guard let version = try? decoder.decode(Version.self, from: bytes) else { return invalid }
            guard version.v == 1 else {
                let json = (try? decoder.decode(Request.self, from: bytes)).map { CLI.wantsJSON($0.args) } ?? false
                return .finished(Self.failure("failed", "Restart NtfyBar.", json: json))
            }
            guard let request = try? decoder.decode(Request.self, from: bytes) else { return invalid }
            if let ticket = ids[request.id] { return .accepted(ticket) }
            let json = CLI.wantsJSON(request.args)
            guard request.expires > Date() else { return .finished(Self.busy(json: json)) }
            guard ready() else { return .starting }
            switch CLI.parse(request.args) {
            case .answer(let answer): return .finished(answer)
            case .command(let command):
                guard command.files.allSatisfy({ $0.hasPrefix("/") && !$0.utf8.contains(0) }) else { return invalid }
                nextTicket += 1
                let ticket = nextTicket
                ids[request.id] = ticket
                tickets[ticket] = Ticket(id: request.id)
                Task {
                    let answer = await run(command, request.input)
                    let reply = Reply.finished(answer)
                    let size = (try? JSONEncoder().encode(answer).count) ?? Int.max
                    tickets[ticket]?.reply = size <= Self.maxBytes ? reply :
                        .finished(Self.failure("failed", "The answer is too large. Use --limit", json: json))
                    tickets[ticket]?.finishedAt = now()
                    completed.append(ticket)
                    prune()
                }
                return .accepted(ticket)
            }
        case Self.poll:
            guard let ticket = try? decoder.decode(Int.self, from: bytes) else { return invalid }
            return tickets[ticket]?.reply ?? .forgotten
        default: return invalid
        }
    }

    nonisolated static func name(bundleIdentifier: String, environment: [String: String]) -> String {
        let base = bundleIdentifier + ".send"
        guard let directory = environment["NTFYBAR_HOME"] ?? environment["NTFYBAR_CONFIG_DIR"], !directory.isEmpty else { return base }
        let path = CommandLineClient.realPath(directory)
            ?? URL(fileURLWithPath: directory, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL.path
        let hash = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return base + "." + hash
    }

    nonisolated static func isRegistered(_ name: String) -> Bool {
        CFMessagePortCreateRemote(nil, name as CFString) != nil
    }

    nonisolated static func failure(_ code: String, _ message: String, json: Bool, exit: Int32 = 1) -> CLIAnswer {
        CLI.failure(CLIProblem(code, message, exit: exit), json: json)
    }

    private nonisolated static func busy(json: Bool) -> CLIAnswer {
        failure("busy", "NtfyBar is busy. Try again.", json: json)
    }

    nonisolated static func timeout(for args: [String]) -> TimeInterval {
        guard case .command(let command) = CLI.parse(args) else { return 10 }
        switch (command.verb, command.subcommand) {
        case ("send", _), ("--send", _), ("compose", _): return 600
        case ("servers", "test"): return 20
        default: return 10
        }
    }

    nonisolated static func send(_ args: [String], input: String? = nil, id: UUID = UUID(), on name: String,
                                 timeout: TimeInterval? = nil, isRunning: () -> Bool = { false },
                                 launch: (() throws -> Void)? = nil) -> CLIAnswer {
        let timeout = timeout ?? Self.timeout(for: args)
        let json = CLI.wantsJSON(args)
        let clock = ProcessInfo.processInfo
        let deadline = clock.systemUptime + timeout
        let request = Request(id: id, args: args, input: input, expires: Date().addingTimeInterval(timeout))
        guard let bytes = try? JSONEncoder().encode(request), bytes.count <= maxBytes else {
            return failure("failed", "The input is too large", json: json)
        }
        var port = CFMessagePortCreateRemote(nil, name as CFString)
        if port == nil {
            if isRunning() { return busy(json: json) }
            guard let launch else {
                return failure("not-running", "NtfyBar is not running. Open it and try again.", json: json, exit: 3)
            }
            do { try launch() }
            catch { return failure("failed", "Couldn't start NtfyBar.", json: json) }
            while port == nil, clock.systemUptime < deadline {
                Thread.sleep(forTimeInterval: min(0.05, max(0, deadline - clock.systemUptime)))
                port = CFMessagePortCreateRemote(nil, name as CFString)
            }
        }
        guard let port else { return busy(json: json) }
        var submission = exchange(submit, data: bytes, on: port, timeout: deadline - clock.systemUptime)
        while submission == .starting, clock.systemUptime < deadline {
            Thread.sleep(forTimeInterval: min(0.05, max(0, deadline - clock.systemUptime)))
            submission = exchange(submit, data: bytes, on: port, timeout: deadline - clock.systemUptime)
        }
        guard let reply = submission else { return busy(json: json) }
        if case .finished(let answer) = reply { return compatible(answer, json: json) }
        guard case .accepted(let ticket) = reply, let query = try? JSONEncoder().encode(ticket)
        else { return busy(json: json) }

        while let reply = exchange(poll, data: query, on: port, timeout: deadline - clock.systemUptime) {
            if case .finished(let answer) = reply { return compatible(answer, json: json) }
            guard reply == .pending else { break }
            Thread.sleep(forTimeInterval: min(0.05, max(0, deadline - clock.systemUptime)))
        }
        return failure("failed", "NtfyBar took this and did not answer. Look before you try again.", json: json)
    }

    private nonisolated static func compatible(_ answer: CLIAnswer, json: Bool) -> CLIAnswer {
        answer.v == 1 ? answer : failure("failed", "Restart NtfyBar.", json: json)
    }

    nonisolated static func exchange(_ code: Int32, data: Data, on port: CFMessagePort, timeout: TimeInterval) -> Reply? {
        guard timeout > 0 else { return nil }
        var response: Unmanaged<CFData>?
        let sendTimeout = min(0.25, timeout / 2)
        let status = CFMessagePortSendRequest(port, code, data as CFData, sendTimeout, timeout - sendTimeout,
                                              CFRunLoopMode.defaultMode.rawValue, &response)
        guard status == kCFMessagePortSuccess, let payload = response?.takeRetainedValue(),
              CFDataGetLength(payload) <= maxBytes else { return nil }
        let decoder = JSONDecoder()
        let bytes = payload as Data
        if let answer = try? decoder.decode(CLIAnswer.self, from: bytes) { return .finished(answer) }
        return try? decoder.decode(Reply.self, from: bytes)
    }
}
