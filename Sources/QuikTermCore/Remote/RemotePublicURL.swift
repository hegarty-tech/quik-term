import Foundation

/// Works out the address a remote client should actually be pointed at.
///
/// The bind address is usually the *least* useful answer. A correctly set up
/// tailnet has `tailscale serve` terminating TLS and proxying to loopback, so
/// `bind` is `127.0.0.1` precisely because it is not meant to be reached
/// directly — copying `http://127.0.0.1:7677/` hands the user the one URL that
/// cannot work from another device. When a serve proxy for our port exists, its
/// public name is the honest answer; otherwise fall back to the bind address.
enum RemotePublicURL {
    /// Where `tailscale` lives. The standalone build installs a CLI; the
    /// bundled one is the fallback (the App Store build cannot serve at all,
    /// so it simply has no matching proxy and we fall through).
    static let cliPaths = [
        "/usr/local/bin/tailscale",
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
    ]

    /// The base URL of a serve proxy pointing at `port`, e.g.
    /// `https://mac-studio.tail07292f.ts.net`.
    ///
    /// `tailscale serve status --json` reports:
    /// ```
    /// {"TCP": {"443": {"HTTPS": true}},
    ///  "Web": {"host:443": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:7677"}}}}}
    /// ```
    /// Only a handler rooted at `/` is accepted: the browser client loads its
    /// modules from the server root, so a proxy mounted on a subpath would not
    /// serve it correctly and is better treated as absent.
    ///
    /// - Returns: nil when nothing proxies `port` from the root, or the JSON
    ///   isn't the shape we understand — every one of which means "no serve",
    ///   not "error", so the caller just falls back.
    static func parseServeStatus(_ data: Data, port: UInt16) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let web = root["Web"] as? [String: Any] else { return nil }

        for (hostPort, value) in web.sorted(by: { $0.key < $1.key }) {
            guard let entry = value as? [String: Any],
                  let handlers = entry["Handlers"] as? [String: Any],
                  let rootHandler = handlers["/"] as? [String: Any],
                  let proxy = rootHandler["Proxy"] as? String,
                  proxiesOurPort(proxy, port: port) else { continue }

            // The Web key is "host:port"; an IPv6 literal would be bracketed,
            // so split on the last colon rather than the first.
            guard let colon = hostPort.lastIndex(of: ":") else { continue }
            let host = String(hostPort[hostPort.startIndex..<colon])
            let servePort = String(hostPort[hostPort.index(after: colon)...])
            // Serve is HTTPS in practice; 443 is elided so the URL reads clean.
            return servePort == "443" ? "https://\(host)" : "https://\(host):\(servePort)"
        }
        return nil
    }

    /// True when `proxy` ("http://127.0.0.1:7677") targets `port`.
    private static func proxiesOurPort(_ proxy: String, port: UInt16) -> Bool {
        guard let url = URL(string: proxy) else { return false }
        return url.port == Int(port)
    }

    /// The full URL to hand a remote client, token fragment included.
    ///
    /// - Parameter serveBase: a detected serve base, or nil to use the bind.
    static func url(serveBase: String?, bind: String, port: UInt16, token: String) -> String {
        if let serveBase, !serveBase.isEmpty {
            return "\(serveBase)/#\(token)"
        }
        return "http://\(bracketedHost(bind)):\(port)/#\(token)"
    }

    /// An IPv6 literal needs brackets before a `:port` suffix; anything else is
    /// passed through. Already-bracketed input is left alone.
    static func bracketedHost(_ host: String) -> String {
        guard host.contains(":"), !host.hasPrefix("[") else { return host }
        return "[\(host)]"
    }

    // MARK: - Recognising ourselves

    /// True when `url` addresses *this* QuikTerm's own remote server.
    ///
    /// Pointing a browser tab at our own remote URL is a loop with teeth: the
    /// remote client loads, authenticates and **attaches**, `hide_panel_on_attach`
    /// then slides the desktop panel away, and under the default `hidden_only`
    /// resize policy the now-hidden panel hands the pane grid to the remote.
    /// The app hides itself in response to its own browser tab -- and because
    /// the offending tab is persisted and restored, it does it again on every
    /// launch. Recognising the URL is how that is refused.
    ///
    /// Every origin that reaches our server is covered:
    ///
    /// - the configured `bind` on `port` (the literal address in config.toml);
    /// - loopback on `port` -- `127.0.0.0/8`, `localhost` and `::1` -- which is
    ///   how the default `bind = "127.0.0.1"` is actually typed;
    /// - the `tailscale serve` base fronting us, host *and* port, which is the
    ///   form the user copies out of the menu bar
    ///   (`https://mac-studio.tail07292f.ts.net:8443`).
    ///
    /// Deliberately *narrow*: pointing a browser tab at some **other** machine's
    /// QuikTerm is the headline use case, so nothing but our own host/port
    /// combinations may be refused. A `bind` of `0.0.0.0` also answers on this
    /// Mac's LAN address, which this does not enumerate -- that would mean
    /// walking the interface list to refuse an address the user would have had
    /// to go looking for, and the loop it protects against is the one typed
    /// from the menu bar's copied URL.
    ///
    /// - Parameter serveBase: a serve base as `detectServeBase` returns it, or
    ///   nil when nothing fronts us.
    static func isOwnRemote(_ url: URL, bind: String, port: UInt16,
                            serveBase: String? = nil) -> Bool {
        guard let host = normalizedHost(url.host), let urlPort = effectivePort(of: url)
        else { return false }
        // Scheme is deliberately not compared: whatever answers on our host and
        // port *is* us, and `https://127.0.0.1:7677` is a typo for our own
        // server rather than a different one.
        if urlPort == Int(port), host == normalizedHost(bind) || isLoopback(host) {
            return true
        }
        guard let serveBase, !serveBase.isEmpty,
              let base = URL(string: serveBase),
              let baseHost = normalizedHost(base.host),
              let basePort = effectivePort(of: base)
        else { return false }
        return host == baseHost && urlPort == basePort
    }

    /// Case-folded, bracket-free, trailing-dot-free host. Nil for a URL with
    /// no host at all (`about:blank`, `file:///...`), which can never be us.
    static func normalizedHost(_ host: String?) -> String? {
        guard var host = host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        // "example.com." and "example.com" are the same name to a resolver.
        while host.hasSuffix(".") { host = String(host.dropLast()) }
        guard !host.isEmpty else { return nil }
        // The fully written-out IPv6 loopback, so it compares equal to "::1".
        return host == "0:0:0:0:0:0:0:1" ? "::1" : host
    }

    /// The port a URL actually talks to, filling in the scheme's default.
    /// Nil when neither is known, which makes a port comparison impossible
    /// rather than accidentally true.
    static func effectivePort(of url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "http", "ws": return 80
        case "https", "wss": return 443
        default: return nil
        }
    }

    /// Whether `host` (already normalized) reaches this machine's loopback.
    /// The whole `127.0.0.0/8` block counts, not just `127.0.0.1`.
    static func isLoopback(_ host: String) -> Bool {
        host == "localhost" || host == "::1" || host.hasPrefix("127.")
    }

    /// What asking the tailscale CLI about our port actually established.
    ///
    /// Three outcomes, not two, and the difference is load-bearing. `nil` used
    /// to mean all of "no CLI installed", "the CLI failed" and "the CLI
    /// answered and nothing serves us" -- which let a transient failure (login
    /// before `tailscaled` is ready, a Tailscale restart, a VPN toggle) be read
    /// as a definite "nothing serves us" and delete the remembered base. See
    /// `AppDelegate.adoptServeBase` for why deleting it on a guess is the
    /// dangerous direction.
    enum ServeDetection: Equatable {
        /// A serve proxy fronts our port, at this base.
        case served(String)
        /// The CLI answered, and nothing serves our port. A fact.
        case notServed
        /// No CLI on disk, the CLI failed, or its output was unreadable. Not a
        /// fact about serve at all -- only about our ability to ask.
        case unknown
    }

    /// Asks the tailscale CLI whether it is serving our port.
    ///
    /// Bounded and best-effort: this runs from a menu click and from app
    /// launch, so a missing, hung or unhappy CLI must degrade rather than stall
    /// the UI -- but it degrades to `.unknown`, which callers must not confuse
    /// with `.notServed`. `runner` is injected so the parsing above can be
    /// tested without a tailnet.
    static func detectServe(
        port: UInt16,
        runner: (String, [String]) -> Data? = runCLI
    ) -> ServeDetection {
        var answered = false
        for path in cliPaths where FileManager.default.isExecutableFile(atPath: path) {
            guard let data = runner(path, ["serve", "status", "--json"]) else { continue }
            if let base = parseServeStatus(data, port: port) { return .served(base) }
            // `parseServeStatus` returns nil both for "valid status, nothing
            // serving us" and for "output I cannot read". Only the first is a
            // fact about serve, so only the first counts as having asked.
            if (try? JSONSerialization.jsonObject(with: data)) != nil { answered = true }
        }
        return answered ? .notServed : .unknown
    }

    /// The base alone, for callers with nothing to decide -- `copyRemoteURL`
    /// falls back to the bind either way, so "no serve" and "could not ask"
    /// genuinely are the same answer there.
    static func detectServeBase(
        port: UInt16,
        runner: (String, [String]) -> Data? = runCLI
    ) -> String? {
        guard case .served(let base) = detectServe(port: port, runner: runner) else {
            return nil
        }
        return base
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
