# Remote Access — Known Limitations and Follow-Ups

Recorded at merge time for the remote-access branch. Everything here was
found by review, consciously deferred, and judged non-blocking. Nothing
in this list is a known-broken user-facing feature.

## Worth fixing when the area is next touched

- **`removeSink` is asynchronous**, so one trailing output callback from a
  previously-attached session can arrive after the client's next `attached`
  ack. Pre-existing; the real fix is a synchronous removal path on
  `PtySession`. Effect is at most a few stale bytes on a pane switch.
- **Multi-viewer resize ownership.** A non-writer's resize applies to the
  pty. Writer ownership now transfers on resize, but the underlying model
  (one grid, last writer wins) still lets two attached clients fight.
- **`PtySession` child does not reset the signal mask/dispositions before
  `execve`.** If the app ever leaves a signal ignored (e.g. `SIGPIPE`),
  that survives into the shell and its children.
- **fd hygiene loop caps at 1024** and `listenFD`/`relayFD` lack
  `FD_CLOEXEC`. Each item's rationale cites the other; with a raised
  `RLIMIT_NOFILE` a high-numbered fd could leak into a user shell.
- **WebSocket conformance gaps:** unmasked client frames are accepted,
  RSV bits unchecked, control frames not validated as ≤125 bytes,
  interleaved fragmented messages not rejected. Bounded by the 16 MB frame
  cap; a browser never triggers them.
- **`applicationWillTerminate` does not `stop()` the server**, so remote
  clients see a raw TCP drop instead of a close frame, and `qtmux-*.sock`
  files accumulate in `TMPDIR`.
- **Auth rate-limit state resets on config reload** (a fresh `RemoteAuth`
  is constructed per server start); only the token is file-backed.
- **`RemoteAuth` caches the token for the process lifetime**, so rotating
  the token file on disk needs an app restart.
- **Backpressure and liveness constants** (8 MB lag cap, 30 s ping, 90 s
  silence) are code defaults, not `[remote]` config keys.

## Accepted as-is

- **Global auth limiter can be tripped by an unauthenticated peer**, which
  is why established clients (successful auth within 7 days) are exempt.
  Documented tradeoff in `RemoteAuth`'s header.
- **`Host`-based Origin check** does not stop DNS rebinding (both values
  are attacker-controlled in that scenario); the token still gates access,
  so the impact is limited to burning a cooldown.
- **`bind` is unvalidated**, so `0.0.0.0` is accepted. The README warns
  against it; the per-host limiter assumes a tailnet.
- **No `nosniff`/CSP headers** on the static responses.
- **`foregroundPID` is up to one poll stale** by design (lock-cached to
  keep the main thread off the session queue). All consumers tolerate it;
  the quit-time session snapshot is the one that persists a stale value.
- **A single paste larger than the 4 MB pty write cap is dropped** rather
  than queued.

## Test gaps worth closing

- No test joins ssh remote-paste to a real `PtySession` (the remote-paste
  suite hardcodes a foreground pid).
- No restore test exercises a `PtySession`-backed tab.
- No automated coverage of `Resources/remote/app.js` beyond `node --check`.
  This is why the attach-ordering regression shipped green once; the
  ordering invariant is now pinned at the broker and in the E2E instead.
- The backpressure and liveness tests depend on OS socket-buffer behaviour
  rather than pure logic — stable across repeated runs, but the most
  environment-sensitive tests in the suite.
