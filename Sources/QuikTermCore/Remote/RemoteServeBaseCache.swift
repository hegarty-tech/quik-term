import Foundation
import QuikTermControl

/// Remembers the `tailscale serve` base that fronts our remote port, across
/// launches.
///
/// Exists for one reason: `RemotePublicURL.detectServeBase` shells out to the
/// tailscale CLI, so it cannot be answered synchronously, and the answer is
/// needed *before* the session is restored — a browser tab persisted at our own
/// public URL is loaded inside `applicationDidFinishLaunching`, long before any
/// background detection could hop back to main. Without a remembered value the
/// own-remote refusal is nil-and-permissive at exactly the moment the loop it
/// prevents would re-run.
///
/// A cache, deliberately: it is written from detection, never by the user, and
/// losing it costs one launch of the sweep in `AppDelegate.adoptServeBase`
/// rather than any correctness.
///
/// What clears it is the subtle part. Detection is three-way
/// (`RemotePublicURL.ServeDetection`) precisely so that only
/// `.notServed` -- the CLI answered, and nothing serves our port -- may remove
/// this file. `.unknown` (no CLI, the CLI failed, unreadable output) must leave
/// it alone: QuikTerm launches at login and can easily beat `tailscaled` to it,
/// and a Tailscale restart or VPN toggle does the same mid-session. Clearing on
/// that guess would leave the *next* launch seeding nil, failing to recognise
/// the tailnet URL a persisted browser tab still holds, and re-entering the
/// loop this whole mechanism exists to prevent.
///
/// So the file is deliberately biased towards keeping a stale value: a stale
/// base costs one false refusal of one URL, explained in the pane and editable
/// in the URL bar, while a missing one costs a force-quit.
public final class RemoteServeBaseCache {
    private let url: URL

    public static var defaultURL: URL { QuikPaths.remoteServeBase() }

    public init(url: URL) {
        self.url = url
    }

    /// The remembered base, or nil if there is none (or the file is empty or
    /// unreadable -- all of which mean "nothing known", never an error).
    public func load() -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Writes `base`, or removes the file when it is nil/empty.
    ///
    /// Best-effort, like every other store here: a failed write means the next
    /// launch falls back to detection, which is the behaviour this cache exists
    /// to improve on rather than depend on.
    public func save(_ base: String?) {
        guard let base, !base.isEmpty else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(base.utf8).write(to: url, options: .atomic)
        } catch {
            NSLog("QuikTerm: serve-base cache write failed: \(error)")
        }
    }
}
