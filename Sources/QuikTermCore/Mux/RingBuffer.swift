import Foundation

/// Byte ring for attach replay. Data-backed: once full, every append pays
/// an O(capacity) front-trim — which is still fine at terminal throughput
/// and a ~1 MB capacity (a memmove of ~1 MB per output chunk is nothing
/// next to the work of rendering it).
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
