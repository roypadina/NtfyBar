import Foundation

public struct FileBurst: Sendable {
    private var last: Date?
    private var count = 0

    public init() {}

    public mutating func add(at now: Date) -> Int {
        if let last, (0...5).contains(now.timeIntervalSince(last)) { count += 1 } else { count = 1 }
        last = now
        return count
    }
}
