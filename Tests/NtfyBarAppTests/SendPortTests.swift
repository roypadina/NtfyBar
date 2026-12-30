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
        let port = try #require(SendPort(name: name, now: { clock.now }) { command, input in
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
        clock.now = Date().addingTimeInterval(601)
        #expect(try await offMain { SendPort.send(["status"], id: id, on: name) } == expected)
        #expect(calls == 2)
    }

    @Test func boundsChecksVersionAndRejectsExpiredInput() async throws {
        var calls = 0
        let port = try #require(SendPort(name: name) { _, _ in
            calls += 1
            return CLIAnswer(out: String(repeating: "z", count: 4_000_000))
        })
        defer { port.stop() }
        let name = name
        try await offMain {
            let remote = try #require(CFMessagePortCreateRemote(nil, name as CFString))
            let bad = SendPort.Request(v: 9, id: UUID(), args: ["status"], input: nil, expires: .distantFuture)
            let late = SendPort.Request(id: UUID(), args: ["status"], input: nil, expires: .distantPast)
            let requests = [(try JSONEncoder().encode(bad), "Restart NtfyBar."),
                            (try JSONEncoder().encode(late), "busy"),
                            (Data(repeating: 32, count: 4_000_001), "The input is too large")]
            for (bytes, message) in requests {
                let reply = try #require(SendPort.exchange(SendPort.submit, data: bytes, on: remote, timeout: 2))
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
        let port = try #require(SendPort(name: name) { _, _ in
            calls += 1
            return CLIAnswer(out: "done")
        })
        defer { port.stop() }
        let (name, id) = (name, UUID())
        try await offMain {
            let remote = try #require(CFMessagePortCreateRemote(nil, name as CFString))
            let request = SendPort.Request(id: id, args: ["status"], input: nil, expires: .distantFuture)
            let bytes = try JSONEncoder().encode(request)
            let first = try #require(SendPort.exchange(SendPort.submit, data: bytes, on: remote, timeout: 2))
            guard case .accepted(let ticket) = first else { Issue.record("Expected acceptance"); return }
            // The first client never polls. A retry with the same ID still gets the answer.
            #expect(SendPort.send(["status"], id: id, on: name).out == "done")
            #expect(SendPort.exchange(SendPort.submit, data: bytes, on: remote, timeout: 2) == first)
            for _ in 0..<50 { #expect(SendPort.send(["status"], on: name).exit == 0) }
            let absent = SendPort.exchange(SendPort.poll, data: try JSONEncoder().encode(ticket), on: remote, timeout: 2)
            #expect(absent == .forgotten)
        }
        #expect(calls == 51)
    }

    @Test func acceptedClientTellsTheUserWhenTheHostDisappears() async throws {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let port = try #require(SendPort(name: name) { _, _ in
            signal.yield()
            try? await Task.sleep(for: .milliseconds(350))
            return CLIAnswer()
        })
        let name = name
        async let answer = offMain { SendPort.send(["status", "--json"], on: name, timeout: 2) }
        for await _ in started { break }
        port.stop()
        #expect(try await answer.err.contains("NtfyBar took this and did not answer. Look before you try again."))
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
            SendPort.send(["--send", "/example/file"], on: name, timeout: 2, launch: { requested.signal() })
        }
        let didRequest = try await offMain { requested.wait(timeout: .now() + 2) == .success }
        #expect(didRequest)
        let port = try #require(SendPort(name: name) { command, _ in
            #expect(command.mayStartApp)
            return CLIAnswer(out: "opened")
        })
        defer { port.stop() }
        #expect(try await sent.out == "opened")
    }

    @Test func aPortThatNeverAcceptsIsBusy() async throws {
        let name = name
        let port = try #require(SendPort(name: name, ready: { false }) { _, _ in
            Issue.record("An unready app must not run a command")
            return CLIAnswer()
        })
        defer { port.stop() }
        let answer = try await offMain { SendPort.send(["status", "--json"], on: name, timeout: 0.15) }
        #expect(answer.exit == 1 && answer.err.contains("\"busy\""))
    }

    @Test func distinguishesAbsentBusyAndAcceptedSilence() async throws {
        let name = name
        #expect(try await offMain { SendPort.send(["status"], on: name).exit } == 3)
        #expect(try await offMain { SendPort.send(["status", "--json"], on: name, isRunning: { true }).err }.contains("\"busy\""))
        let port = try #require(SendPort(name: name) { _, _ in
            try? await Task.sleep(for: .milliseconds(350))
            return CLIAnswer()
        })
        defer { port.stop() }
        let answer = try await offMain { SendPort.send(["status"], on: name, timeout: 0.15) }
        #expect(answer.exit == 1)
        #expect(answer.err.contains("NtfyBar took this and did not answer. Look before you try again."))
        #expect(SendPort.timeout(for: ["send", "--topic", "Notes", "--text", "hello"]) == 600)
        #expect(SendPort.timeout(for: ["compose", "--topic", "Notes", "file.txt"]) == 600)
        #expect(SendPort.timeout(for: ["servers", "test", "A"]) == 20)
        #expect(SendPort.timeout(for: ["pause"]) == 10)
    }
}

@MainActor private final class PortClock {
    var now = Date()
}

func offMain<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(with: Result(catching: body)) }
    }
}
