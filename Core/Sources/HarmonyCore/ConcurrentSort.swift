import Foundation

extension Array where Element: Sendable {
    /// `sorted(by:)` spread over a few cores, for long lists whose comparison is slow, such as names
    /// compared the way Finder does.
    func concurrentlySorted(by precedes: @escaping @Sendable (Element, Element) -> Bool) -> [Element] {
        let parts = Swift.min(4, ProcessInfo.processInfo.activeProcessorCount)
        guard parts > 1, count >= 512 else { return sorted(by: precedes) }
        let size = (count + parts - 1) / parts
        var runs = stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
        runs = runs.concurrentMap { $0.sorted(by: precedes) }
        while runs.count > 1 {
            let pairs = stride(from: 0, to: runs.count, by: 2).map { Array<[Element]>(runs[$0...].prefix(2)) }
            runs = pairs.concurrentMap { $0.count == 2 ? Self.merge($0[0], $0[1], by: precedes) : $0[0] }
        }
        return runs[0]
    }

    private static func merge(_ a: [Element], _ b: [Element], by precedes: (Element, Element) -> Bool) -> [Element] {
        var result: [Element] = []
        result.reserveCapacity(a.count + b.count)
        var i = 0
        var j = 0
        while i < a.count, j < b.count {
            // Equal elements keep their order, as `sorted` does.
            if precedes(b[j], a[i]) {
                result.append(b[j])
                j += 1
            } else {
                result.append(a[i])
                i += 1
            }
        }
        result += a[i...]
        result += b[j...]
        return result
    }

    private func concurrentMap<Result: Sendable>(_ transform: @Sendable (Element) -> Result) -> [Result] {
        let results = Slots<Result>(count: count)
        DispatchQueue.concurrentPerform(iterations: count) { results.set(transform(self[$0]), at: $0) }
        return results.values
    }
}

/// Work started on another thread. Reading `value` waits for it.
final class ConcurrentResult<Value: Sendable>: Sendable {
    private let slot = Slots<Value>(count: 1)
    private let group = DispatchGroup()

    init(_ work: @escaping @Sendable () -> Value) {
        DispatchQueue.global(qos: .userInitiated).async(group: group) { [slot] in slot.set(work(), at: 0) }
    }

    var value: Value {
        group.wait()
        return slot.values[0]
    }
}

/// Results that arrive from several threads, each in its own place.
private final class Slots<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value?]

    init(count: Int) { stored = Array(repeating: nil, count: count) }
    func set(_ value: Value, at index: Int) { lock.withLock { stored[index] = value } }
    var values: [Value] { lock.withLock { stored.compactMap { $0 } } }
}
