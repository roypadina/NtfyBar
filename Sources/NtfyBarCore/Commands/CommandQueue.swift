import Foundation

struct WaitingCommand: Codable, Equatable, Sendable {
    var topicId: UUID
    var messageId: String
    var label: String
    var settings: CommandSettings? = nil
    var output: CommandOutput? = nil
    var shortcut: String? = nil
    /// What the command gets as the message: a downloaded long text is not in the history.
    var text: String? = nil

    func effect(for stored: Message) -> Effect? {
        var message = stored
        if let text, text != stored.body { (message.ntfy.message, message.ntfy.attachment) = (text, nil) }
        if let settings { return .runCommand(settings, message, label: label, output: output) }
        if let shortcut { return .runShortcut(name: shortcut, message) }
        return nil
    }
}

/// Commands run one at a time per topic, in arrival order. A topic's queue holds at most `cap`
/// waiting jobs; on overflow the oldest waiting job is dropped (and logged).
@MainActor
public final class CommandQueue {
    public struct Job: Sendable {
        public var topicId: UUID
        public var run: @Sendable () async -> CommandResult
        public var onDone: @MainActor (CommandResult) -> Void
        var saved: WaitingCommand?
        var isWanted: @MainActor () -> Bool

        public init(topicId: UUID, isWanted: @escaping @MainActor () -> Bool = { true },
                    run: @escaping @Sendable () async -> CommandResult, onDone: @escaping @MainActor (CommandResult) -> Void) {
            self.topicId = topicId
            self.isWanted = isWanted
            self.run = run
            self.onDone = onDone
        }
    }

    private enum Entry {
        case job(Job)
        /// The place of a message whose text is still downloading.
        case reservation(String)

        var job: Job? { if case let .job(job) = self { job } else { nil } }
        func reserves(_ id: String) -> Bool { if case .reservation(id) = self { true } else { false } }
    }

    public let cap: Int
    private var waiting: [UUID: [Entry]] = [:]
    private var ready: [UUID: Job] = [:]  // next to start; still counted as not started
    private var running: Set<UUID> = []
    private var sealed = false
    public private(set) var dropped = 0

    public init(cap: Int = 50) {
        self.cap = max(0, cap)
    }

    func reserve(for message: Message) {
        guard !sealed else { return }
        waiting[message.topicId, default: []].append(.reservation(message.ntfy.id))
    }

    func release(for message: Message) {
        waiting[message.topicId]?.removeAll { $0.reserves(message.ntfy.id) }
        drain(message.topicId)
    }

    public func enqueue(_ job: Job) {
        guard !sealed else { return }
        let topicId = job.topicId
        var q = waiting[topicId, default: []]
        let index = job.saved.flatMap { saved in q.firstIndex { $0.reserves(saved.messageId) } } ?? q.endIndex
        q.insert(.job(job), at: index)
        waiting[topicId] = q
        drain(topicId)
        if pending(topicId) > cap, let first = waiting[topicId]?.firstIndex(where: { $0.job != nil }) {
            waiting[topicId]?.remove(at: first)
            dropped += 1
            Log.command.error("command queue full for a topic; dropped the oldest waiting command")
        }
    }

    var hasPendingWork: Bool { !running.isEmpty || !ready.isEmpty }

    public func pending(_ topicId: UUID) -> Int { waiting[topicId]?.compactMap(\.job).count ?? 0 }

    /// Commands behind a text that is still downloading.
    var held: [WaitingCommand] {
        waiting.values.flatMap { q in q.drop { $0.job != nil }.compactMap { $0.job?.saved } }
    }

    /// Everything not started yet, once: nothing starts after it. nil = taken before.
    func takeWaiting() -> [WaitingCommand]? {
        guard !sealed else { return nil }
        sealed = true
        let jobs = Set(waiting.keys).union(ready.keys).flatMap { topicId in
            [ready[topicId]?.saved].compactMap { $0 } + (waiting[topicId] ?? []).compactMap { $0.job?.saved }
        }
        ready.removeAll()
        waiting.removeAll()
        return jobs
    }

    private func drain(_ topicId: UUID) {
        guard !running.contains(topicId), ready[topicId] == nil, let job = waiting[topicId]?.first?.job else { return }
        waiting[topicId]?.removeFirst()
        ready[topicId] = job
        Task {
            guard let job = ready.removeValue(forKey: topicId) else { return }
            if job.isWanted() {
                running.insert(topicId)
                let result = await job.run()
                job.onDone(result)
                running.remove(topicId)
            } else {
                Log.command.info("dropped a waiting command that is no longer wanted")
            }
            drain(topicId)
        }
    }
}
