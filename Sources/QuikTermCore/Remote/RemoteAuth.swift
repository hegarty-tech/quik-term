import Foundation
import Security

/// Bearer token + per-host brute-force cooldown for the remote server.
/// Transport security is the tailnet's job (spec); this keeps a random
/// LAN process or mistyped URL from driving someone's shells.
final class RemoteAuth {
    static let maxFailures = 3
    static let cooldown: TimeInterval = 300

    private let tokenURL: URL
    private let now: () -> Date
    private var failures: [String: (count: Int, last: Date)] = [:]
    private let lock = NSLock()

    init(tokenURL: URL, now: @escaping () -> Date = Date.init) {
        self.tokenURL = tokenURL
        self.now = now
    }

    func token() throws -> String {
        if let existing = try? String(contentsOf: tokenURL, encoding: .utf8) {
            let trimmed = existing.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            == errSecSuccess else {
            throw CocoaError(.fileWriteUnknown)
        }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(
            at: tokenURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data(token.utf8).write(to: tokenURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
        return token
    }

    func verify(_ candidate: String, from host: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let time = now()
        if let f = failures[host], f.count >= Self.maxFailures {
            if time.timeIntervalSince(f.last) < Self.cooldown { return false }
            failures[host] = nil
        }
        let ok = (try? token()) == candidate && !candidate.isEmpty
        if ok {
            failures[host] = nil
        } else {
            let count = (failures[host]?.count ?? 0) + 1
            failures[host] = (count, time)
            NSLog("quikterm remote: auth failure %d from %@", count, host)
        }
        return ok
    }
}
