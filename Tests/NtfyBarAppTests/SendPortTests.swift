import CoreFoundation
import Foundation
import Testing
import NtfyBarCore
@testable import NtfyBarApp

@MainActor
struct SendPortTests {
    private let name = "ntfybar.test." + UUID().uuidString
    private let expected = CLIAnswer(out: "done\n")

    @Test func duplicateSharesTheTicketAndAnswerUntilItExpires() async throws {
        var calls = 0
        let clock = PortClock()
        let expected = expected
        let port = try #require(SendPort(name: name, uptime: { clock.now }) { command, input, _ in
            #expect(command.verb == "status")
            #expect(input == nil)
            calls += 1
            try? await Task.sleep(for: .milliseconds(100))
            return expected
        })
        defer { port.stop() }
        let (name, id) = (name, UUID())
        async let first = offMain { SendPort.send(["status"], id: id, on: name) }
        async let second = offMain { SendPort.send(["status"], id: id, on: name) }
        #expect(try await [first, second] == [expected, expected])
        #expect(calls == 1)
        clock.now += 601
        #expect(try await offMain { SendPort.send(["status"], id: id, on: name) } == expected)
        #expect(calls == 2)
    }

    @Test func boundsChecksVersionAndRejectsExpiredInput() async throws {
        var calls = 0
        let port = try #require(SendPort(name: name) { _, _, _ in
            calls += 1
            return CLIAnswer(out: String(repeating: "z", count: 4_000_000))
        })
        defer { port.stop() }
        let (name, instance) = (name, port.instance)
        try await offMain {
            let remote = try #require(CFMessagePortCreateRemote(nil, name as CFString))
            let bad = SendPort.Request(v: 9, instance: instance, id: UUID(), args: ["status"], input: nil, expires: .distantFuture)
            let late = SendPort.Request(instance: instance, id: UUID(), args: ["status"], input: nil, expires: .distantPast)
            #expect(SendPort.exchange(SendPort.submit, data: try JSONEncoder().encode(late), on: remote, timeout: 20) == .declined)
            let requests = [(try JSONEncoder().encode(bad), "Restart NtfyBar."),
                            (Data(repeating: 32, count: 4_000_001), "The input is too large")]
            for (bytes, message) in requests {
                let reply = try #require(SendPort.exchange(SendPort.submit, data: bytes, on: remote, timeout: 20))
                guard case .finished(let answer) = reply else { Issue.record("Expected a failure"); continue }
                #expect(answer.exit == 1)
                #expect(answer.err.contains(message))
            }
            #expect(SendPort.send(["status", "--json"], on: name).err.contains("The answer is too large. Use --limit"))
        }
        #expect(calls == 1)
    }

    @Test func keepsOnlyFiftyAnswersAndCompletesWithoutTheClient() async throws {
        var calls = 0
        let port = try #require(SendPort(name: name) { _, _, _ in
            calls += 1
            return CLIAnswer(out: "done")
        })
        defer { port.stop() }
        let (name, id, instance) = (name, UUID(), port.instance)
        try await offMain {
            let remote = try #require(CFMessagePortCreateRemote(nil, name as CFString))
            let request = SendPort.Request(instance: instance, id: id, args: ["status"], input: nil, expires: .distantFuture)
            let bytes = try JSONEncoder().encode(request)
            let first = try #require(SendPort.exchange(SendPort.submit, data: bytes, on: remote, timeout: 20))
            guard case .accepted(let ticket) = first else { Issue.record("Expected acceptance"); return }
            // The first client never polls. A retry with the same ID still gets the answer.
            #expect(SendPort.send(["status"], id: id, on: name).out == "done")
            #expect(SendPort.exchange(SendPort.submit, data: bytes, on: remote, timeout: 20) == first)
            for _ in 0..<50 { #expect(SendPort.send(["status"], on: name).exit == 0) }
            let absent = SendPort.exchange(SendPort.poll, data: try JSONEncoder().encode(ticket), on: remote, timeout: 20)
            #expect(absent == .forgotten)
            let replay = SendPort.send(["status"], id: id, on: name)
            #expect(replay.err.contains("NtfyBar took this and did not answer. Look before you try again."))
        }
        #expect(calls == 51)
    }

    @Test func acceptedClientTellsTheUserWhenTheHostDisappears() async throws {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let port = try #require(SendPort(name: name) { _, _, _ in
            signal.yield()
            try? await Task.sleep(for: .seconds(60))
            return CLIAnswer()
        })
        let name = name
        async let answer = {
            defer { signal.finish() }  // a request that never came must not leave the test waiting
            return try await offMain { SendPort.send(["status", "--json"], on: name, timeout: 20) }
        }()
        for await _ in started { break }
        port.stop()
        #expect(try await answer.err.contains("NtfyBar took this and did not answer. Look before you try again."))
    }

    @Test func aTicketCannotReadAnotherStartsAnswer() async throws {
        let first = try #require(SendPort(name: name) { _, _, _ in CLIAnswer(out: "old") })
        defer { first.stop() }
        let successorName = name + ".successor"
        let successor = try #require(SendPort(name: successorName) { _, _, _ in CLIAnswer(out: "new") })
        defer { successor.stop() }
        let (name, oldInstance, newInstance) = (name, first.instance, successor.instance)
        try await offMain {
            let firstPort = try #require(CFMessagePortCreateRemote(nil, name as CFString))
            let newPort = try #require(CFMessagePortCreateRemote(nil, successorName as CFString))
            let encoder = JSONEncoder()
            let oldRequest = SendPort.Request(instance: oldInstance, id: UUID(), args: ["status"], input: nil, expires: .distantFuture)
            let bytes = try encoder.encode(oldRequest)
            let old = SendPort.exchange(SendPort.submit, data: bytes, on: firstPort, timeout: 20)
            guard case .accepted(let ticket) = old else { Issue.record("Expected an old ticket"); return }
            #expect(SendPort.send(["status"], on: successorName).out == "new")
            #expect(ticket.instance == oldInstance && ticket.instance != newInstance)
            #expect(ticket.number == 1)
            #expect(SendPort.exchange(SendPort.poll, data: try encoder.encode(ticket), on: newPort, timeout: 20) == .wrongInstance)
            #expect(SendPort.exchange(SendPort.submit, data: bytes, on: newPort, timeout: 20) == .wrongInstance)
        }
    }

    @Test func aReplacedInstanceNeverReceivesARetryAfterLostAcceptance() async throws {
        let dropper = LostReplies(dropAll: true)
        let port = try startDroppingPort(dropper, name: name)
        defer { CFMessagePortInvalidate(port) }
        dropper.onSubmit = { [weak dropper] in dropper?.instance = UUID() }
        let name = name
        let answer = try await offMain { SendPort.send(["status"], on: name, timeout: 20) }
        #expect(answer.err.contains("NtfyBar took this and did not answer"))
        #expect(dropper.ids.count == 1)
    }

    @Test func aVanishedPortNeverReceivesARetryAfterLostAcceptance() async throws {
        let (requests, signal) = AsyncStream<Void>.makeStream()
        let dropper = LostReplies(dropAll: true)
        let port = try startDroppingPort(dropper, name: name)
        defer { CFMessagePortInvalidate(port) }
        dropper.onSubmit = { signal.yield() }
        let name = name
        async let answer = {
            defer { signal.finish() }  // a request that never came must not leave the test waiting
            return try await offMain { SendPort.send(["status"], on: name, timeout: 20) }
        }()
        for await _ in requests { break }
        CFMessagePortInvalidate(port)
        var invocations = 0
        let successor = try #require(SendPort(name: name) { _, _, _ in
            invocations += 1
            return CLIAnswer(out: "new")
        })
        defer { successor.stop() }
        #expect(try await answer.err.contains("NtfyBar took this and did not answer"))
        #expect(invocations == 0)
    }

    @Test func clientDoesNotLaunchAnOversizedRequestAndCanWaitForLaunch() async throws {
        let name = name
        let oversized = String(repeating: "x", count: 4_000_000)
        let failed = try await offMain {
            SendPort.send(["status", oversized], on: name, launch: { _ = Issue.record("Oversized input started the app") })
        }
        #expect(failed.err.contains("The input is too large"))
        let requested = DispatchSemaphore(value: 0)
        async let sent = offMain {
            SendPort.send(["--send", "/example/file"], on: name, timeout: 20, launch: { requested.signal() })
        }
        let didRequest = try await offMain { requested.wait(timeout: .now() + 20) == .success }
        #expect(didRequest)
        let port = try #require(SendPort(name: name) { command, _, _ in
            #expect(command.mayStartApp)
            return CLIAnswer(out: "opened")
        })
        defer { port.stop() }
        #expect(try await sent.out == "opened")
    }

    @Test func aPortThatIsNotReadyNeverIssuesATicket() async throws {
        let name = name
        let port = try #require(SendPort(name: name, ready: { false }) { _, _, _ in
            Issue.record("An unready app must not run a command")
            return CLIAnswer()
        })
        defer { port.stop() }
        let instance = port.instance
        try await offMain {
            let remote = try #require(CFMessagePortCreateRemote(nil, name as CFString))
            let request = SendPort.Request(instance: instance, id: UUID(), args: ["status"], input: nil, expires: .distantFuture)
            let reply = SendPort.exchange(SendPort.submit, data: try JSONEncoder().encode(request), on: remote, timeout: 20)
            #expect(reply == .starting)
        }
    }

    @Test func limitsPendingCommandsWithoutConsumingAnotherID() async throws {
        let gate = PendingCommands()
        let port = try #require(SendPort(name: name) { _, _, _ in
            await gate.wait()
            return CLIAnswer()
        })
        defer {
            gate.release()
            port.stop()
        }
        let (name, instance) = (name, port.instance)
        try await offMain {
            let remote = try #require(CFMessagePortCreateRemote(nil, name as CFString))
            let encoder = JSONEncoder()
            for _ in 0..<100 {
                let request = SendPort.Request(instance: instance, id: UUID(), args: ["status"], input: nil, expires: .distantFuture)
                let reply = SendPort.exchange(SendPort.submit, data: try encoder.encode(request), on: remote, timeout: 20)
                if case .accepted = reply {} else { Issue.record("Expected a ticket") }
            }
            let refused = SendPort.send(["status", "--json"], on: name)
            #expect(refused.err.contains("\"busy\""))
        }
        for _ in 0..<50 where gate.calls.count < 100 { await Task.yield() }
        #expect(gate.calls.count == 100)
    }

    @Test func retriesLostSubmissionAndPollWithTheSameID() async throws {
        let dropper = LostReplies(dropAll: false)
        let port = try startDroppingPort(dropper, name: name)
        defer { CFMessagePortInvalidate(port) }
        let name = name
        let answer = try await offMain { SendPort.send(["status"], on: name, timeout: 20) }
        #expect(answer.out == "done")
        #expect(dropper.ids.count >= 2 && Set(dropper.ids).count == 1)
        #expect(dropper.polls >= 2)
    }

    @Test func submissionWithoutAReplyIsUncertain() async throws {
        let dropper = LostReplies(dropAll: true)
        let port = try startDroppingPort(dropper, name: name)
        defer { CFMessagePortInvalidate(port) }
        let name = name
        let answer = try await offMain { SendPort.send(["status"], on: name, timeout: 20) }  // a busy CI once held the main thread for 7
        #expect(answer.err.contains("NtfyBar took this and did not answer"))
        #expect(dropper.ids.count >= 2 && Set(dropper.ids).count == 1)
    }

    private func startDroppingPort(_ dropper: LostReplies, name: String) throws -> CFMessagePort {
        var context = CFMessagePortContext()
        context.info = Unmanaged.passUnretained(dropper).toOpaque()
        var unused = DarwinBoolean(false)
        let port = try #require(CFMessagePortCreateLocal(nil, name as CFString, { _, code, data, pointer in
            guard let pointer else { return nil }
            let bytes = data.map { $0 as Data } ?? Data()
            let address = UInt(bitPattern: pointer)
            let reply = MainActor.assumeIsolated {
                let pointer = UnsafeRawPointer(bitPattern: address)!
                let dropper = Unmanaged<LostReplies>.fromOpaque(pointer).takeUnretainedValue()
                return dropper.reply(code, data: bytes)
            }
            return reply.map { Unmanaged.passRetained($0 as CFData) }
        }, &context, &unused))
        let source = try #require(CFMessagePortCreateRunLoopSource(nil, port, 0))
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return port
    }

    @Test func distinguishesAbsentBusyAndAcceptedSilence() async throws {
        let name = name
        #expect(try await offMain { SendPort.send(["status"], on: name).exit } == 3)
        #expect(try await offMain { SendPort.send(["status", "--json"], on: name, isRunning: { true }).err }.contains("\"busy\""))
        let port = try #require(SendPort(name: name) { _, _, _ in
            try? await Task.sleep(for: .seconds(60))
            return CLIAnswer()
        })
        defer { port.stop() }
        let answer = try await offMain { SendPort.send(["status"], on: name, timeout: 20) }  // a busy CI once held the main thread for 7
        #expect(answer.exit == 1)
        #expect(answer.err.contains("NtfyBar took this and did not answer. Look before you try again."))
        #expect(SendPort.timeout(for: ["send", "--topic", "Notes", "--text", "hello"]) == 600)
        #expect(SendPort.timeout(for: ["compose", "--topic", "Notes", "file.txt"]) == 10)
        #expect(SendPort.timeout(for: ["servers", "test", "A"]) == 20)
        #expect(SendPort.timeout(for: ["pause"]) == 10)
    }
}

@MainActor private final class PortClock {
    var now: TimeInterval = 1000
}

@MainActor private final class PendingCommands {
    var calls: [CheckedContinuation<Void, Never>] = []
    private var released = false

    func wait() async {
        if !released { await withCheckedContinuation { calls.append($0) } }
    }

    func release() {
        released = true
        calls.forEach { $0.resume() }
        calls.removeAll()
    }
}

@MainActor private final class LostReplies {
    let dropAll: Bool
    var instance = UUID()
    var onSubmit: () -> Void = {}
    var ids: [UUID] = []
    var polls = 0

    init(dropAll: Bool) { self.dropAll = dropAll }

    func reply(_ code: Int32, data: Data) -> Data? {
        let encoder = JSONEncoder()
        if code == SendPort.identify { return try? encoder.encode(SendPort.Reply.instance(instance)) }
        if code == SendPort.submit, let request = try? JSONDecoder().decode(SendPort.Request.self, from: data) {
            ids.append(request.id)
            onSubmit()
            return dropAll || ids.count == 1 ? nil :
                try? encoder.encode(SendPort.Reply.accepted(.init(instance: instance, number: 1)))
        }
        polls += 1
        return polls == 1 ? nil : try? encoder.encode(CLIAnswer(out: "done"))
    }
}

func offMain<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(with: Result(catching: body)) }
    }
}
