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

    /// Asks the tailscale CLI whether it is serving our port.
    ///
    /// Bounded and best-effort: this runs from a menu click, so a missing,
    /// hung or unhappy CLI must degrade to "no serve" rather than stall the
    /// UI. `runner` is injected so the parsing above can be tested without a
    /// tailnet.
    static func detectServeBase(
        port: UInt16,
        runner: (String, [String]) -> Data? = runCLI
    ) -> String? {
        for path in cliPaths where FileManager.default.isExecutableFile(atPath: path) {
            guard let data = runner(path, ["serve", "status", "--json"]) else { continue }
            if let base = parseServeStatus(data, port: port) { return base }
        }
        return nil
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
