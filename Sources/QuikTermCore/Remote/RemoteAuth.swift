import Foundation
import Security

/// Bearer token + per-host brute-force cooldown for the remote server.
/// Transport security is the tailnet's job (spec); this keeps a random
/// LAN process or mistyped URL from driving someone's shells.
final class RemoteAuth {
    static let maxFailures = 3
    static let cooldown: TimeInterval = 300
    static let globalFailureLimit = 15

    private let tokenURL: URL
    private let now: () -> Date
    private var failures: [String: (count: Int, last: Date)] = [:]
    private var globalFailures: [(time: Date, host: String)] = []
    private let lock = NSLock()

    init(tokenURL: URL, now: @escaping () -> Date = Date.init) {
        self.tokenURL = tokenURL
        self.now = now
    }

    func token() throws -> String {
        if let existing = try? String(contentsOf: tokenURL, encoding: .utf8) {
            let trimmed = existing.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
                return trimmed
            }
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            == errSecSuccess else {
            throw CocoaError(.fileWriteUnknown)
        }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        try FileManager.default.createDirectory(
            at: tokenURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try Data(token.utf8).write(to: tokenURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
        return token
    }

    // Constant-time token comparison (mitigates timing side channels)
    private func constantTimeEquals(_ expected: String, _ candidate: String) -> Bool {
        let expBytes = [UInt8](expected.utf8)
        let candBytes = [UInt8](candidate.utf8)
        let maxLen = max(expBytes.count, candBytes.count)

        var accumulator: UInt8 = 0
        for i in 0..<maxLen {
            let exp = i < expBytes.count ? expBytes[i] : 0
            let cand = i < candBytes.count ? candBytes[i] : 0
            accumulator |= exp ^ cand
        }

        return accumulator == 0 && expBytes.count == candBytes.count
    }

    func verify(_ candidate: String, from host: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let time = now()

        // Prune expired global failures
        globalFailures = globalFailures.filter { f in
            time.timeIntervalSince(f.time) < Self.cooldown
        }

        // Check global rate limit (15 failures within 300s → reject all)
        if globalFailures.count >= Self.globalFailureLimit {
            return false
        }

        // Prune expired per-host entries (older than cooldown)
        failures = failures.filter { _, f in
            time.timeIntervalSince(f.last) < Self.cooldown
        }

        // Check cooldown for this host
        if let f = failures[host], f.count >= Self.maxFailures {
            if time.timeIntervalSince(f.last) < Self.cooldown { return false }
            failures[host] = nil
        }

        // Fetch token and compare with constant-time function
        let actualToken = try? token()
        let ok = constantTimeEquals(actualToken ?? "", candidate) && !candidate.isEmpty

        if ok {
            failures[host] = nil
        } else {
            let count = (failures[host]?.count ?? 0) + 1
            failures[host] = (count, time)
            globalFailures.append((time, host))

            // Cap per-host at 256 entries; evict oldest if needed
            if failures.count > 256 {
                let oldest = failures.min { $0.value.last < $1.value.last }
                if let (hostKey, _) = oldest {
                    failures.removeValue(forKey: hostKey)
                }
            }

            NSLog("quikterm remote: auth failure %d from %@", count, host)
        }
        return ok
    }
}
