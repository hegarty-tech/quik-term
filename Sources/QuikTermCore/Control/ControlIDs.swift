import Foundation

/// tmux-style stable handles (%1, @2, …): assigned on first sight, held
/// weakly, never reused — an agent's saved handle can go stale but can
/// never silently point at a different pane.
final class ControlIDRegistry<Object: AnyObject> {
    private struct WeakBox { weak var object: Object? }

    private let prefix: String
    private var next = 1
    private var idsByObject = [ObjectIdentifier: String]()
    private var objectsByID = [String: WeakBox]()

    init(prefix: String) {
        self.prefix = prefix
    }

    func id(for object: Object) -> String {
        let identifier = ObjectIdentifier(object)
        if let existing = idsByObject[identifier] {
            // Verify the cached entry still has a live object (handles reallocation at same address)
            if objectsByID[existing]?.object != nil {
                return existing
            }
            // ObjectIdentifier reused after deallocation — clean up and continue
            idsByObject.removeValue(forKey: identifier)
            objectsByID.removeValue(forKey: existing)
        }
        let id = "\(prefix)\(next)"
        next += 1
        idsByObject[identifier] = id
        objectsByID[id] = WeakBox(object: object)
        return id
    }

    func object(for id: String) -> Object? {
        guard let boxed = objectsByID[id]?.object else {
            objectsByID[id] = nil // prune the dead entry
            return nil
        }
        return boxed
    }
}
