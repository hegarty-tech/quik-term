import Foundation

/// Keeps QuikTerm's `tailscale serve` mapping in place.
///
/// Serve config is a single shared resource: any app can claim a path, and
/// nothing tells the previous owner it lost one. QuikTerm's mapping was
/// silently replaced across a reboot when another app claimed the root, and
/// the only symptom was a remote URL that answered with someone else's app.
/// Claiming its own `https` port at launch — and re-claiming it whenever it
/// has gone missing — makes that self-healing instead of a silent breakage.
///
/// Deliberately opt-in (`[remote] serve_https_port`): mutating shared
/// Tailscale state is not something to do to a user who never asked.
enum RemoteServeRegistrar {
    /// Whether `tailscale serve` needs to be told about us.
    ///
    /// False when the reported config already roots `servePort` at our local
    /// port — the common case, where re-registering would be pointless churn.
    /// True when nothing serves us, or something serves us somewhere else
    /// (a stale mapping from a previous `port` or `serve_https_port`).
    ///
    /// Unparseable output counts as "needs registering": the command is
    /// idempotent, so acting on a garbled status is cheaper than a remote URL
    /// that quietly stays dead.
    static func needsRegistering(_ status: Data, port: UInt16, servePort: UInt16) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: status) as? [String: Any],
              let web = root["Web"] as? [String: Any] else { return true }
        for (hostPort, value) in web {
            guard let entry = value as? [String: Any],
                  let handlers = entry["Handlers"] as? [String: Any],
                  let rootHandler = handlers["/"] as? [String: Any],
                  let proxy = rootHandler["Proxy"] as? String,
                  URL(string: proxy)?.port == Int(port) else { continue }
            // Only the root path counts, and only on the port we want: the
            // browser client loads its modules from the server root, so a
            // subpath mount would not serve it.
            let servedOn = hostPort.split(separator: ":").last.map(String.init) ?? "443"
            if servedOn == String(servePort) { return false }
        }
        return true
    }

    /// Ensures serve routes `servePort` to `127.0.0.1:port`, doing nothing if
    /// it already does or if no tailscale CLI is installed.
    ///
    /// Best-effort by design: this runs at app start, so a missing, slow or
    /// unhappy CLI must leave the app alone rather than delay or fail launch.
    /// Returns what it did so the caller can log it.
    @discardableResult
    static func ensure(
        port: UInt16,
        servePort: UInt16,
        runner: (String, [String]) -> Data? = runCLI
    ) -> Outcome {
        guard servePort > 0 else { return .disabled }
        for path in RemotePublicURL.cliPaths
        where FileManager.default.isExecutableFile(atPath: path) {
            guard let status = runner(path, ["serve", "status", "--json"]) else { continue }
            if !needsRegistering(status, port: port, servePort: servePort) {
                return .alreadyServed
            }
            let ok = runner(path, ["serve", "--bg", "--https=\(servePort)",
                                   "http://127.0.0.1:\(port)"]) != nil
            return ok ? .registered : .failed
        }
        return .noCLI
    }

    enum Outcome: Equatable {
        /// `serve_https_port` is 0 — the user hasn't asked us to manage serve.
        case disabled
        /// A mapping for our port already exists on the wanted port.
        case alreadyServed
        /// We (re-)registered the mapping.
        case registered
        /// The CLI is present but the registration didn't take.
        case failed
        /// No tailscale CLI installed; nothing to do.
        case noCLI
    }

    private static func runCLI(_ path: String, _ args: [String]) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        // Read before waiting: a full pipe buffer would deadlock the wait.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }
}
