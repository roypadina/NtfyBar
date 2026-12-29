import CoreFoundation
import Foundation
import Testing
import NtfyBarCore
@testable import NtfyBarApp

@MainActor
struct SendPortTests {
    private let name = "ntfybar.test.\(UUID().uuidString)"
    private let command = SendCommand(topic: "Notes", files: ["/example/photo.jpg"])

    @Test func clientFollowsTheSendAndADuplicateIDDoesNotSendAgain() async throws {
        var calls: [SendCommand] = []
        let expected = SendResult(ok: true, text: "Sent")
        let port = try #require(SendPort(name: name) { command in
            calls.append(command)
            try? await Task.sleep(for: .milliseconds(350))
            return expected
        })
        defer { port.stop() }
        port.start()
        let (name, command, id) = (name, command, UUID())
        async let first = onOwnThread { SendPort.send(command, id: id, on: name) }
        async let retry = onOwnThread { SendPort.send(command, id: id, on: name) }
        let replies = try await [first, retry]
        #expect(replies == [expected, expected])
        #expect(calls == [command])
    }

    @Test func portReportsFailedSendsAndKeepsOnlyTheLastFiftyResults() async throws {
        var calls = 0
        let expected = SendResult(ok: false, text: "Send failed")
        let port = try #require(SendPort(name: name) { _ in
            calls += 1
            return expected
        })
        defer { port.stop() }
        port.start()
        let (name, command, firstID) = (name, command, UUID())
        let firstTicket = try await onOwnThread {
            let remote = try #require(CFMessagePortCreateRemote(nil, name as CFString))
            let first = try #require(SendPort.exchange(1, data: JSONEncoder().encode(SendPort.Request(id: firstID, command: command)), on: remote, timeout: 20))
            guard case .accepted(let ticket) = first else { throw PortTestError.expectedTicket }
            #expect(SendPort.send(command, id: firstID, on: name) == expected)
            return ticket
        }
        let lastID = UUID()
        let last = try await onOwnThread {
            let remote = try #require(CFMessagePortCreateRemote(nil, name as CFString))
            for i in 0..<50 {
                #expect(SendPort.send(command, id: i == 49 ? lastID : UUID(), on: name) == expected)
            }
            return SendPort.exchange(2, data: try JSONEncoder().encode(firstTicket), on: remote, timeout: 20)
        }
        #expect(last == .error("The send request was not found."))
        #expect(try await onOwnThread { SendPort.send(command, id: firstID, on: name) } ==
                SendResult(ok: false, text: "The send request was not found."))
        #expect(try await onOwnThread { SendPort.send(command, id: lastID, on: name) } == expected)
        #expect(calls == 51)
    }

    @Test func malformedOversizedAndUnknownPortMessagesGetErrors() async throws {
        let port = try #require(SendPort(name: name) { _ in
            Issue.record("Invalid requests must not run a send")
            return SendResult(ok: true, text: "")
        })
        defer { port.stop() }
        port.start()
        let name = name
        try await onOwnThread {
            let remote = try #require(CFMessagePortCreateRemote(nil, name as CFString))
            let invalid = SendPort.Request(id: UUID(), command: SendCommand(topic: nil, files: ["photo.jpg"]))
            let late = SendPort.Request(id: UUID(), command: SendCommand(topic: nil, files: ["/example/photo.jpg"]), expires: .distantPast)
            for (message, data) in [(1, Data()), (1, try JSONEncoder().encode(invalid)), (1, try JSONEncoder().encode(late)),
                                    (2, Data("null".utf8)), (3, Data("0".utf8)),
                                    (1, Data(repeating: 32, count: 1_048_577))] as [(Int32, Data)] {
                let reply = SendPort.exchange(message, data: data, on: remote, timeout: 20)
                #expect(reply == .error("Invalid send request."))
            }
        }
    }

    @Test func aSendWhoseAppClosesIsReportedAsOpen() async throws {
        let (sending, started) = AsyncStream.makeStream(of: Void.self)
        let port = try #require(SendPort(name: name) { _ in
            started.yield()
            try? await Task.sleep(for: .seconds(5))
            return SendResult(ok: true, text: "Sent")
        })
        port.start()
        let (name, command) = (name, command)
        async let client = onOwnThread { SendPort.send(command, on: name, timeout: 20) }
        for await _ in sending { break }
        try await Task.sleep(for: .milliseconds(400))  // the number is on its way back
        port.stop()
        #expect(try await client == SendResult(ok: false, text: "NtfyBar stopped answering. Check whether the files went out before you send them again."))
    }

    @Test func missingPortTimesOutAndOversizedClientRequestFailsBeforeLaunch() async throws {
        let (name, command) = (name, command)
        let result = try await onOwnThread { SendPort.send(command, on: name, timeout: 0.03) }
        #expect(result == SendResult(ok: false, text: "NtfyBar's send port did not respond."))
        let oversized = SendCommand(topic: nil, files: ["/" + String(repeating: "a", count: 1_048_576)])
        let rejected = try await onOwnThread {
            SendPort.send(oversized, on: name) { Issue.record("Oversized requests must not launch the app") }
        }
        #expect(rejected == SendResult(ok: false, text: "The send request is too large."))
    }

    @Test func clientWaitsForAnAppToStartAndReportsLaunchFailure() async throws {
        let (name, command) = (name, command)
        let failed = try await onOwnThread {
            SendPort.send(command, on: name) { throw PortTestError.launchFailed }
        }
        #expect(failed == SendResult(ok: false, text: "Couldn't start NtfyBar."))

        let launching = DispatchSemaphore(value: 0)
        async let client = onOwnThread { SendPort.send(command, on: name, timeout: 20) { launching.signal() } }
        let launchCalled = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: launching.wait(timeout: .now() + 20) == .success)
            }
        }
        #expect(launchCalled)
        let expected = SendResult(ok: true, text: "Opened Publish.")
        let port = try #require(SendPort(name: name) { _ in expected })
        defer { port.stop() }
        port.start()
        #expect(try await client == expected)
    }

    @Test func entryDescribesSendOptionsAndPreparesABackgroundLaunchWithCleanEnvironment() {
        let bundle = URL(fileURLWithPath: "/example/NtfyBar.app")
        let normal = Entry.sendLaunch(bundleURL: bundle, environment: ["EXAMPLE": "value"])
        #expect(normal.executableURL?.path == "/usr/bin/open")
        #expect(normal.environment == [:])
        #expect(normal.arguments == ["-g", "-a", bundle.path, "--env", "NTFYBAR_SEND_LAUNCH=1"])
        let isolated = Entry.sendLaunch(bundleURL: bundle, environment: ["NTFYBAR_TEST": "1", "NTFYBAR_CONFIG_DIR": "/example/profile"])
        #expect(isolated.environment == [:])
        #expect(isolated.arguments == (normal.arguments ?? []) + ["-n", "--env", "NTFYBAR_CONFIG_DIR=/example/profile", "--env", "NTFYBAR_TEST=1"])
        #expect(Entry.usage.contains("[--topic <label or name>] --send <file>…"))
    }

    @Test func portNamesIsolateTestProfiles() {
        let bundle = "com.example.ntfybar"
        let normal = SendPort.name(bundleIdentifier: bundle, environment: [:])
        let first = SendPort.name(bundleIdentifier: bundle, environment: ["NTFYBAR_TEST": "1", "NTFYBAR_CONFIG_DIR": "/example/first"])
        let second = SendPort.name(bundleIdentifier: bundle, environment: ["NTFYBAR_TEST": "1", "NTFYBAR_CONFIG_DIR": "/example/second"])
        #expect(normal == "com.example.ntfybar.send")
        #expect(first.hasPrefix(normal + "."))
        #expect(first != second)
    }
}

/// The client blocks. In a Task it would hold one of the few threads that every other test shares.
private func onOwnThread<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    let result: Result<T, Error> = await withCheckedContinuation { done in
        Thread { done.resume(returning: Result(catching: work)) }.start()
    }
    return try result.get()
}

private enum PortTestError: Error { case expectedTicket, launchFailed }
