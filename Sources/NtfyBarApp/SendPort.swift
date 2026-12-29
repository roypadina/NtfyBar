import CoreFoundation
import CryptoKit
import Foundation
import NtfyBarCore

struct SendResult: Codable, Equatable, Sendable {
    let ok: Bool
    let text: String
}

@MainActor
final class SendPort {
    private nonisolated static let maxBytes = 1_048_576

    struct Request: Codable, Sendable {
        let id: UUID
        let command: SendCommand
        /// The command has given up by then: an app that was busy must not send after all.
        var expires = Date().addingTimeInterval(15)
    }

    enum Reply: Codable, Equatable, Sendable {
        case accepted(Int), pending, finished(SendResult), error(String)
    }

    private let send: (SendCommand) async -> SendResult
    private var local: CFMessagePort?
    private var nextTicket = 0
    private var tickets: [UUID: Int] = [:]
    private var replies: [Int: Reply] = [:]
    private var completed: [Int] = []

    init?(name: String, send: @escaping (SendCommand) async -> SendResult) {
        self.send = send
        var context = CFMessagePortContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        var unused = DarwinBoolean(false)
        guard let port = CFMessagePortCreateLocal(nil, name as CFString, { _, code, data, context in
            guard let context else { return nil }
            return MainActor.assumeIsolated {
                let server = Unmanaged<SendPort>.fromOpaque(context).takeUnretainedValue()
                let reply = server.receive(code, data: data)
                let payload = (try? JSONEncoder().encode(reply)).flatMap { $0.count <= SendPort.maxBytes ? $0 : nil }
                    ?? (try? JSONEncoder().encode(Reply.error(localized("The send result is too large."))))
                return payload.map { Unmanaged.passRetained($0 as CFData) }
            }
        }, &context, &unused), !unused.boolValue else { return nil }
        local = port
    }

    func start() {
        guard let local, let source = CFMessagePortCreateRunLoopSource(nil, local, 0) else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    deinit {
        if let local { CFMessagePortInvalidate(local) }
    }

    func stop() {
        if let local { CFMessagePortInvalidate(local) }
        local = nil
    }

    private func receive(_ code: Int32, data: CFData?) -> Reply {
        let invalid = Reply.error(localized("Invalid send request."))
        guard let data, CFDataGetLength(data) <= Self.maxBytes else { return invalid }
        let decoder = JSONDecoder()
        switch code {
        case 1:
            guard let request = try? decoder.decode(Request.self, from: data as Data),
                  request.command.files.allSatisfy({ $0.hasPrefix("/") && !$0.utf8.contains(0) }),
                  request.command.topic.map({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? true
            else { return invalid }
            if let ticket = tickets[request.id] { return .accepted(ticket) }
            guard request.expires > Date() else { return invalid }
            nextTicket += 1
            let ticket = nextTicket
            tickets[request.id] = ticket
            replies[ticket] = .pending
            Task {
                replies[ticket] = .finished(await send(request.command))
                completed.append(ticket)
                if completed.count > 50 {
                    replies[completed.removeFirst()] = nil
                }
            }
            return .accepted(ticket)
        case 2:
            guard let ticket = try? decoder.decode(Int.self, from: data as Data) else { return invalid }
            return replies[ticket] ?? .error(localized("The send request was not found."))
        default:
            return invalid
        }
    }

    nonisolated static func name(bundleIdentifier: String, environment: [String: String]) -> String {
        let base = bundleIdentifier + ".send"
        guard let directory = environment["NTFYBAR_CONFIG_DIR"], !directory.isEmpty else { return base }
        let path = URL(fileURLWithPath: directory).standardizedFileURL.path
        let hash = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return base + "." + hash
    }

    nonisolated static func isRegistered(_ name: String) -> Bool {
        CFMessagePortCreateRemote(nil, name as CFString) != nil
    }

    nonisolated static func send(_ command: SendCommand, id: UUID = UUID(), on name: String,
                                 timeout: TimeInterval = 15, launch: () throws -> Void = {}) -> SendResult {
        let unavailable = SendResult(ok: false, text: localized("NtfyBar's send port did not respond."))
        guard let request = try? JSONEncoder().encode(Request(id: id, command: command, expires: Date().addingTimeInterval(timeout))), request.count <= maxBytes else {
            return SendResult(ok: false, text: localized("The send request is too large."))
        }
        let clock = ProcessInfo.processInfo
        let deadline = clock.systemUptime + timeout
        var remote = CFMessagePortCreateRemote(nil, name as CFString)
        if remote == nil {
            do { try launch() } catch {
                return SendResult(ok: false, text: localized("Couldn't start NtfyBar."))
            }
            while remote == nil, clock.systemUptime < deadline {
                Thread.sleep(forTimeInterval: max(0, min(0.05, deadline - clock.systemUptime)))
                remote = CFMessagePortCreateRemote(nil, name as CFString)
            }
        }
        guard let remote, let accepted = exchange(1, data: request, on: remote, timeout: deadline - clock.systemUptime) else { return unavailable }
        if case .error(let message) = accepted { return SendResult(ok: false, text: message) }
        guard case .accepted(let ticket) = accepted, let query = try? JSONEncoder().encode(ticket) else { return unavailable }

        while let reply = exchange(2, data: query, on: remote, timeout: timeout) {
            switch reply {
            case .pending: Thread.sleep(forTimeInterval: 0.1)
            case .finished(let result): return result
            case .error(let message): return SendResult(ok: false, text: message)
            case .accepted: return unavailable
            }
        }
        return SendResult(ok: false, text: localized("NtfyBar stopped answering. Check whether the files went out before you send them again."))
    }

    nonisolated static func exchange(_ code: Int32, data: Data, on port: CFMessagePort, timeout: TimeInterval) -> Reply? {
        guard timeout > 0 else { return nil }
        var response: Unmanaged<CFData>?
        let sendTimeout = min(0.25, timeout / 2)
        let status = CFMessagePortSendRequest(port, code, data as CFData, sendTimeout, timeout - sendTimeout,
                                              CFRunLoopMode.defaultMode.rawValue, &response)
        guard status == kCFMessagePortSuccess, let payload = response?.takeRetainedValue(),
              CFDataGetLength(payload) <= maxBytes else { return nil }
        return try? JSONDecoder().decode(Reply.self, from: payload as Data)
    }
}
