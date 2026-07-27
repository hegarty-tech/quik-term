import Foundation

/// Byte ring for attach replay. Data-backed: the occasional O(capacity)
/// front-trim is fine at terminal throughput and a ~1 MB capacity.
struct RingBuffer {
    private var storage = Data()
    private let capacity: Int

    init(capacity: Int) { self.capacity = capacity }

    mutating func append(_ data: Data) {
        storage.append(data)
        if storage.count > capacity {
            storage.removeFirst(storage.count - capacity)
        }
    }

    var contents: Data { storage }
}
