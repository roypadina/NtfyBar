import Foundation
import Network

final class LoopbackHTTP: @unchecked Sendable {
    struct Request {
        let method: String
        let target: String
        let authorization: String?
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "NtfyBarTests.LoopbackHTTP")
    private let lock = NSLock()
    private var log: [Request] = []
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private let response: String?

    init(response: String? = "200 OK\r\nContent-Length: 11\r\n\r\n{\"id\":\"ok\"}") throws {
        self.response = response.map {
            "HTTP/1.1 " + $0.replacingOccurrences(of: "\r\n", with: "\r\nConnection: close\r\n", range: $0.range(of: "\r\n"))
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    var requests: [Request] { lock.withLock { log } }

    func start() async throws -> URL {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            let id = ObjectIdentifier(connection)
            lock.withLock { connections[id] = connection }
            connection.stateUpdateHandler = { [weak self] state in
                if case .cancelled = state { _ = self?.lock.withLock { self?.connections.removeValue(forKey: id) } }
            }
            connection.start(queue: queue)
            receive(connection, buffered: Data())
        }
        return try await withCheckedThrowingContinuation { result in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    result.resume(returning: URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!)
                case let .failed(error), let .waiting(error):
                    listener.stateUpdateHandler = nil
                    result.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
        lock.withLock { Array(connections.values) }.forEach { $0.cancel() }
    }

    private func receive(_ connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, ended, error in
            guard let self, let data, error == nil else { connection.cancel(); return }
            let bytes = buffered + data
            guard let end = bytes.range(of: Data("\r\n\r\n".utf8)) else {
                if ended || bytes.count >= 65_536 { connection.cancel() } else { receive(connection, buffered: bytes) }
                return
            }
            let lines = String(decoding: bytes[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let length = lines.dropFirst().first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
            if bytes.count - end.upperBound < length {
                if ended || bytes.count >= 65_536 { connection.cancel() } else { receive(connection, buffered: bytes) }
                return
            }
            let requestLine = lines[0].split(separator: " ")
            let authorization = lines.dropFirst().first { $0.lowercased().hasPrefix("authorization:") }
                .map { $0.dropFirst("authorization:".count).trimmingCharacters(in: .whitespaces) }
            lock.withLock {
                log.append(Request(method: requestLine.first.map(String.init) ?? "",
                                   target: requestLine.dropFirst().first.map(String.init) ?? "", authorization: authorization))
            }
            guard let response else { return }
            connection.send(content: Data(response.utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { error in
                if error != nil { connection.cancel() }
                else { connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in connection.cancel() } }
            })
        }
    }
}
