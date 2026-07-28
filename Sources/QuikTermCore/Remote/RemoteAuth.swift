import Foundation
import Security

/// Bearer token + per-host brute-force cooldown for the remote server.
/// Transport security is the tailnet's job (spec); this keeps a random
/// LAN process or mistyped URL from driving someone's shells.
///
/// The global limiter (15 failures in 300s) exists to backstop a
/// distributed attack across forged hosts, which the per-host cooldown
/// alone can't see — but on its own it hands that same attacker a denial of
/// service against the real user. Hence `knownGood`: a host that
/// authenticated successfully in the last 7 days skips the global window
/// entirely, so an attacker's failures can never lock out the phone that
/// was working yesterday. Known-good hosts still get their own per-host
/// cooldown, so a stolen-then-guessing client isn't exempt from anything
/// that matters.
final class RemoteAuth {
    static let maxFailures = 3
    static let cooldown: TimeInterval = 300
    static let globalFailureLimit = 15
    static let knownGoodWindow: TimeInterval = 7 * 24 * 3600  // 7 days

    private let tokenURL: URL
    private let now: () -> Date
    private var failures: [String: (count: Int, last: Date)] = [:]
    private var globalFailures: [(time: Date, host: String)] = []
    private var knownGood: [String: Date] = [:]
    private let lock = NSLock()

    /// The token, read (or generated) exactly once. Held in memory so
    /// `verify` — which runs per authentication attempt, under `lock`, from
    /// the network — never touches the filesystem: a peer spraying guesses
    /// otherwise drove a file read plus a `setAttributes` call each time,
    /// and an *unauthenticated first* request would create the token file as
    /// a side effect. Loading eagerly in `init` moves that creation back to
    /// where it belongs, app startup. Guarded by its own lock rather than
    /// `lock`, which `verify` already holds when it asks for the token.
    private let tokenLock = NSLock()
    private var cachedToken: String?

    init(tokenURL: URL, now: @escaping () -> Date = Date.init) {
        self.tokenURL = tokenURL
        self.now = now
        cachedToken = try? loadOrCreateToken()
    }

    func token() throws -> String {
        tokenLock.lock()
        defer { tokenLock.unlock() }
        if let cachedToken { return cachedToken }
        // Only reachable if `init`'s eager load failed (unreadable
        // directory, no entropy); retry so a transient failure at launch
        // isn't permanent.
        let loaded = try loadOrCreateToken()
        cachedToken = loaded
        return loaded
    }

    private func loadOrCreateToken() throws -> String {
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

        knownGood = knownGood.filter { _, last in
            time.timeIntervalSince(last) < Self.knownGoodWindow
        }
        globalFailures = globalFailures.filter { f in
            time.timeIntervalSince(f.time) < Self.cooldown
        }

        let isKnownGood = knownGood[host] != nil
        if !isKnownGood && globalFailures.count >= Self.globalFailureLimit {
            return false
        }

        failures = failures.filter { _, f in
            time.timeIntervalSince(f.last) < Self.cooldown
        }

        // The per-host cooldown applies to known-good hosts too.
        if let f = failures[host], f.count >= Self.maxFailures {
            if time.timeIntervalSince(f.last) < Self.cooldown { return false }
            failures[host] = nil
        }

        let actualToken = try? token()
        let ok = constantTimeEquals(actualToken ?? "", candidate) && !candidate.isEmpty

        if ok {
            failures[host] = nil
            knownGood[host] = time

            // Both tables are keyed by attacker-supplied-ish host strings,
            // so both are capped, evicting oldest-first.
            if knownGood.count > 64 {
                let oldest = knownGood.min { $0.value < $1.value }
                if let (hostKey, _) = oldest {
                    knownGood.removeValue(forKey: hostKey)
                }
            }
        } else {
            let count = (failures[host]?.count ?? 0) + 1
            failures[host] = (count, time)
            globalFailures.append((time, host))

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
