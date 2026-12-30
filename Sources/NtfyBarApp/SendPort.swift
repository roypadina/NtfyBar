import CoreFoundation
import CryptoKit
import Foundation
import NtfyBarCore

@MainActor
final class SendPort {
    nonisolated static let submit: Int32 = 3
    nonisolated static let poll: Int32 = 4
    nonisolated static let identify: Int32 = 5
    private nonisolated static let maxBytes = 4_000_000

    struct Request: Codable, Sendable {
        var v = 1
        var instance: UUID
        let id: UUID
        let args: [String]
        let input: String?
        let expires: Date

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(v, forKey: .v)
            try values.encode(instance, forKey: .instance)
            try values.encode(id, forKey: .id)
            try values.encode(args, forKey: .args)
            try values.encode(input, forKey: .input)
            try values.encode(expires, forKey: .expires)
        }
    }

    struct TicketID: Codable, Equatable, Sendable {
        let instance: UUID
        let number: Int
    }

    enum Reply: Codable, Equatable, Sendable {
        case instance(UUID), accepted(TicketID), starting, declined, pending, forgotten, wrongInstance, finished(CLIAnswer)
    }

    private struct Version: Decodable { let v: Int }

    private struct Ticket {
        let id: UUID
        var reply: Reply = .pending
        var finishedAt: TimeInterval?
    }

    let instance = UUID()
    private let uptime: () -> TimeInterval
    private let ready: () -> Bool
    private let run: (Command, String?, Date) async -> CLIAnswer
    private var local: CFMessagePort?
    private var nextTicket = 0
    private var ids: [UUID: Int] = [:]
    private var tickets: [Int: Ticket] = [:]
    private var completed: [Int] = []
    private var answers: [Int] = []
    private var pendingCount = 0

    init?(name: String, uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, ready: @escaping () -> Bool = { true },
          run: @escaping (Command, String?, Date) async -> CLIAnswer) {
        self.uptime = uptime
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
        let threshold = uptime() - 600
        while let first = completed.first,
              (tickets[first]?.finishedAt ?? -.infinity) <= threshold {
            completed.removeFirst()
            if let ticket = tickets.removeValue(forKey: first) { ids[ticket.id] = nil }
        }
        answers.removeAll { tickets[$0] == nil }
        if answers.count > 50 {
            tickets[answers.removeFirst()]?.reply = .forgotten
        }
    }

    private func receive(_ code: Int32, data: CFData?) -> Reply {
        if code == Self.identify { return .instance(instance) }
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
            guard request.instance == instance else { return .wrongInstance }
            if let ticket = ids[request.id] { return .accepted(.init(instance: instance, number: ticket)) }
            let json = CLI.wantsJSON(request.args)
            guard request.expires > Date() else { return .declined }
            guard ready() else { return .starting }
            switch CLI.parse(request.args) {
            case .answer(let answer): return .finished(answer)
            case .command(let command):
                guard pendingCount < 100 else { return .declined }
                guard command.files.allSatisfy({ $0.hasPrefix("/") && !$0.utf8.contains(0) }) else { return invalid }
                pendingCount += 1
                nextTicket += 1
                let ticket = nextTicket
                ids[request.id] = ticket
                tickets[ticket] = Ticket(id: request.id)
                Task {
                    let answer = await run(command, request.input, request.expires)
                    let reply = Reply.finished(answer)
                    let size = (try? JSONEncoder().encode(answer).count) ?? Int.max
                    tickets[ticket]?.reply = size <= Self.maxBytes ? reply :
                        .finished(Self.failure("failed", "The answer is too large. Use --limit", json: json))
                    tickets[ticket]?.finishedAt = uptime()
                    pendingCount -= 1
                    completed.append(ticket)
                    answers.append(ticket)
                    prune()
                }
                return .accepted(.init(instance: instance, number: ticket))
            }
        case Self.poll:
            guard let ticket = try? decoder.decode(TicketID.self, from: bytes) else { return invalid }
            guard ticket.instance == instance else { return .wrongInstance }
            return tickets[ticket.number]?.reply ?? .forgotten
        default: return invalid
        }
    }

    nonisolated static func name(environment: [String: String]) -> String {
        let base = CommandLineClient.bundleID + ".send"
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
        case ("send", _), ("--send", _): return 600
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
        let encoder = JSONEncoder()
        var request = Request(instance: UUID(), id: id, args: args, input: input, expires: Date().addingTimeInterval(timeout))
        guard var bytes = try? encoder.encode(request), bytes.count <= maxBytes else {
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
        var query: Data?
        var boundInstance: UUID?
        var mayHaveBeenAccepted = false
        func pauseBeforeRetry() {
            Thread.sleep(forTimeInterval: min(0.05, max(0, deadline - clock.systemUptime)))
        }
        while clock.systemUptime < deadline {
            let remaining = deadline - clock.systemUptime
            if remaining < 0.02 {
                Thread.sleep(forTimeInterval: max(0, remaining))
                break
            }
            if port == nil || !CFMessagePortIsValid(port) {
                if mayHaveBeenAccepted { return missingAnswer(json: json) }
                port = CFMessagePortCreateRemote(nil, name as CFString)
                boundInstance = nil
            }
            guard let port else { pauseBeforeRetry(); continue }

            // Recheck before resubmitting a command whose acceptance reply might have been lost.
            // The request also carries the instance so a restart between these two exchanges can't run it.
            if query == nil, boundInstance == nil || mayHaveBeenAccepted {
                let reply = exchange(identify, data: Data(), on: port, timeout: min(0.25, remaining))
                guard let reply else { pauseBeforeRetry(); continue }
                guard case .instance(let current) = reply else {
                    if mayHaveBeenAccepted { return missingAnswer(json: json) }
                    return failure("failed", "Restart NtfyBar.", json: json)
                }
                if current != boundInstance {
                    if mayHaveBeenAccepted { return missingAnswer(json: json) }
                    boundInstance = current
                    request.instance = current
                    guard let updated = try? encoder.encode(request) else {
                        return failure("failed", "Invalid command request.", json: json)
                    }
                    bytes = updated
                }
            }

            let result = attempt(query == nil ? submit : poll, data: query ?? bytes,
                                 on: port, timeout: min(0.25, deadline - clock.systemUptime))
            switch result.reply {
            case .finished(let answer): return compatible(answer, json: json)
            case .accepted(let ticket):
                mayHaveBeenAccepted = true
                guard ticket.instance == boundInstance, let encoded = try? encoder.encode(ticket) else {
                    return missingAnswer(json: json)
                }
                query = encoded
                continue
            case .wrongInstance:
                if mayHaveBeenAccepted { return missingAnswer(json: json) }
                boundInstance = nil
            case .forgotten: return missingAnswer(json: json)
            case .declined where !mayHaveBeenAccepted: return busy(json: json)
            case .none: mayHaveBeenAccepted = mayHaveBeenAccepted || result.mayHaveArrived
            case .instance, .starting, .declined, .pending: break
            }
            pauseBeforeRetry()
        }
        return mayHaveBeenAccepted ? missingAnswer(json: json) : busy(json: json)
    }

    private nonisolated static func missingAnswer(json: Bool) -> CLIAnswer {
        failure("failed", "NtfyBar took this and did not answer. Look before you try again.", json: json)
    }

    private nonisolated static func compatible(_ answer: CLIAnswer, json: Bool) -> CLIAnswer {
        answer.v == 1 ? answer : failure("failed", "Restart NtfyBar.", json: json)
    }

    nonisolated static func exchange(_ code: Int32, data: Data, on port: CFMessagePort, timeout: TimeInterval) -> Reply? {
        attempt(code, data: data, on: port, timeout: timeout).reply
    }

    private nonisolated static func attempt(_ code: Int32, data: Data, on port: CFMessagePort,
                                            timeout: TimeInterval) -> (reply: Reply?, mayHaveArrived: Bool) {
        guard timeout > 0 else { return (nil, false) }
        var response: Unmanaged<CFData>?
        let sendTimeout = timeout / 2
        let status = CFMessagePortSendRequest(port, code, data as CFData, sendTimeout, timeout - sendTimeout,
                                              CFRunLoopMode.defaultMode.rawValue, &response)
        let payload = response?.takeRetainedValue()
        guard status == kCFMessagePortSuccess, let payload, CFDataGetLength(payload) <= maxBytes else {
            return (nil, status != kCFMessagePortSendTimeout && status != kCFMessagePortIsInvalid)
        }
        let decoder = JSONDecoder()
        let bytes = payload as Data
        if let answer = try? decoder.decode(CLIAnswer.self, from: bytes) { return (.finished(answer), true) }
        return (try? decoder.decode(Reply.self, from: bytes), true)
    }
}
