#!/usr/bin/env python3
"""Self-contained end-to-end verification for QuikTerm remote access.

Proves the full chain — browser (this script) -> RemoteServer -> RemoteBroker
-> PtySession -> real shell -> back — against the actual built .app, with NO
manual setup required and a GUARANTEED restore of the user's real files.

SAFETY: launching the real QuikTerm.app auto-restores the user's saved
session (~/Library/Application Support/QuikTerm/session.json) and re-runs
each tab's saved `command`, which can mean re-executing arbitrary CLIs
(including things like `claude --dangerously-skip-permissions`) in real
project directories with no confirmation prompt. This script protects
against that by:

  1. Refusing to run at all if a QuikTerm instance is already using the
     same home (it would otherwise attach to and tear down a live
     session). Instances rooted at a DIFFERENT home are left strictly
     alone — never signalled, never counted as orphans.
  2. Backing up session.json, config.toml, and the remote-token file to
     timestamped copies BEFORE writing anything.
  3. Writing a minimal empty session (no tabs, no saved commands) and a
     temporary config with [remote] enabled on a test port.
  4. Restoring all three files from backup in a `finally` block, so a
     failure, exception, or Ctrl-C partway through still restores the
     user's real files. Restore is verified byte-for-byte; if it can't
     complete, the backup paths are printed prominently for manual
     recovery.

Hand-rolled RFC 6455 WebSocket client (no `websockets` package assumed
installed) — mirrors the framing RemoteServerTests already exercises
against WebSocketCodec/WebSocketFrameDecoder in
Sources/QuikTermCore/Remote/WebSocketCodec.swift.

ISOLATION: set QUIKTERM_HOME to run against a scratch directory instead of
the real `~`, leaving a live QuikTerm untouched. Both this script and the
app it launches honour it (see `quikterm_home` and QuikPaths.swift).
Redirecting only $HOME is NOT enough and is actively dangerous: the app
resolves its home through the directory service, so it would read the real
user's session, re-run their saved commands, and rebind the control socket
their `quikterm` CLI depends on, while this script dutifully backed up a
scratch directory nothing ever touched.

    QUIKTERM_HOME=/tmp/qt-e2e python3 scripts/remote-e2e.py

Usage:
    python3 scripts/remote-e2e.py [--port 47677] [--app-binary PATH]

Port and app-binary can also come from QUIKTERM_E2E_PORT /
QUIKTERM_E2E_APP_BINARY env vars; CLI flags win.
"""
import argparse
import atexit
import base64
import filecmp
import hashlib
import json
import os
import pwd
import shutil
import signal
import socket
import struct
import subprocess
import sys
import threading
import time
import urllib.request
from datetime import datetime
from pathlib import Path

DEFAULT_PORT = 47677

# Pinned into the temp config so the wire assertions have something
# deterministic to check against. Both are deliberately NON-DEFAULT
# (`ctrl+b` and `top` are the defaults): a test that asserts the default
# value passes just as well against a server that dropped the config on
# the floor and hard-coded it.
E2E_LEADER_KEY = "ctrl+a"
E2E_EDGE = "left"
E2E_RESIZE_POLICY = "hidden_only"


def passwd_home() -> Path:
    """The real home from the directory service, ignoring `$HOME`.

    This — not `Path.home()` — is what a QuikTerm instance with no
    `QUIKTERM_HOME` resolves to, because the Swift side goes through
    `FileManager.homeDirectoryForCurrentUser`/`getpwuid` and never reads the
    environment. Using `Path.home()` here instead would make this script
    conclude that the user's real instance lives at whatever `$HOME` this
    script happens to have been given, and refuse to run because it looked
    like a collision with itself.
    """
    return Path(pwd.getpwuid(os.getuid()).pw_dir)


def quikterm_home() -> Path:
    """The home QuikTerm roots its files at — `$QUIKTERM_HOME` when set.

    Must agree with `QuikPaths` on the Swift side (see
    Sources/QuikTermControl/QuikPaths.swift), because this script both
    backs up those files and launches the app that reads them. Note that
    `$HOME` alone is NOT enough on the Swift side: the app resolves its
    home through the directory service, so an app launched with only
    `$HOME` redirected happily reads — and rebinds the control socket of —
    the real user's instance while this script backs up a scratch
    directory that nothing ever touches. `QUIKTERM_HOME` is the override
    both sides honour.
    """
    override = os.environ.get("QUIKTERM_HOME", "").strip()
    return Path(override).expanduser() if override else passwd_home()


HOME = quikterm_home()
SESSION_PATH = HOME / "Library/Application Support/QuikTerm/session.json"
CONFIG_PATH = HOME / ".config/quik-term/config.toml"
TOKEN_PATH = HOME / ".config/quik-term/remote-token"
APP_PROCESS_PATTERN = r"MacOS/QuikTerm$"

# `sun_path` is 104 bytes on Darwin, so a bindable path is at most 103.
# Mirrors QuikPaths.maxSocketPathLength / UnixSocketAddress.maxPathLength.
MAX_SOCKET_PATH = 103
CONTROL_SOCKET_SUFFIX = "/Library/Application Support/QuikTerm/control.sock"


def home_rejection(home: Path) -> "str | None":
    """Why `home` is unusable as a QUIKTERM_HOME, or None if it is fine.

    Mirrors `QuikPaths.resolveHome`. Worth duplicating here because the
    consequence of getting it wrong is otherwise invisible at the point it
    matters: the control socket path overflows `sun_path`, `bind()` fails,
    `AppDelegate.startControlServer` swallows it into an `NSLog`, and the
    run carries on with a `quikterm` CLI that silently cannot reach the
    instance — which this script now depends on for its split and `read`
    checks. `QUIKTERM_HOME=$(mktemp -d)` is roughly 57 bytes against a
    53-byte budget, so this is the obvious way to trip it.
    """
    if not os.environ.get("QUIKTERM_HOME", "").strip():
        return None  # the real home: not ours to validate
    if not str(home).startswith("/"):
        return f"QUIKTERM_HOME={home} is not an absolute path"
    socket_path = f"{home}{CONTROL_SOCKET_SUFFIX}"
    if len(socket_path.encode()) > MAX_SOCKET_PATH:
        budget = MAX_SOCKET_PATH - len(CONTROL_SOCKET_SUFFIX.encode())
        return (f"QUIKTERM_HOME is too long: the control socket path would be "
                f"{len(socket_path.encode())} bytes (limit {MAX_SOCKET_PATH}) "
                f"— {socket_path}. Budget for QUIKTERM_HOME itself is "
                f"{budget} bytes; try something short like /tmp/qt-e2e.")
    return None

PASS: list = []
FAIL: list = []

# Set only by `self_test_restore()`, read (never assigned outside it) by
# `write_temp_config`, `run_protocol_checks`, and `quit_app` — deliberately
# injects a failure at one of the three points a real run could break at,
# so the restore guarantee (backups written before any mutation, restore
# always reached via `finally`, one file's restore failure not blocking
# another's) can be verified against the actual code paths instead of
# asserted from reading the code.
_INJECT_FAILURE: "str | None" = None


def check(name: str, cond: bool, detail: str = "") -> None:
    if cond:
        PASS.append(name)
        print(f"PASS: {name}")
    else:
        FAIL.append(name)
        print(f"FAIL: {name} {detail}")


# --------------------------------------------------------------------------
# Backup / restore
# --------------------------------------------------------------------------

class BackupSet:
    """Records original state (existed-or-not + a timestamped copy) for a
    set of files, then restores every one of them byte-for-byte — or, for
    a file that didn't exist beforehand, removes whatever this run created.
    `restore()` is safe to call even if only some files were ever backed
    up (e.g. this script crashed mid-setup).

    `restore()` is IDEMPOTENT: the first call does the real work and
    caches its result; every call after that just returns the cached
    result without touching the filesystem again. This is what makes it
    safe to call from more than one place — the normal `finally`, a
    signal handler, and an `atexit` hook can all call the exact same
    `restore()` without risk of a second call trying to copy from a
    backup file the first call already verified-and-deleted."""

    def __init__(self, timestamp: str):
        self.timestamp = timestamp
        self.entries: list[dict] = []
        self._restored = False
        self._results: "list[dict] | None" = None

    def backup(self, path: Path, tag: str) -> bool:
        """Backs up `path` if it exists. Returns whether it existed."""
        backup_path = path.with_name(f"{path.name}.e2e-bak-{self.timestamp}")
        existed = path.exists()
        if existed:
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(path, backup_path)
        self.entries.append({
            "tag": tag, "path": path, "backup": backup_path, "existed": existed,
        })
        return existed

    def restore(self) -> list[dict]:
        if self._restored:
            assert self._results is not None
            return self._results
        results = []
        for e in self.entries:
            path, backup, existed, tag = e["path"], e["backup"], e["existed"], e["tag"]
            ok = False
            error = None
            try:
                if existed:
                    shutil.copy2(backup, path)
                    ok = filecmp.cmp(backup, path, shallow=False)
                else:
                    if path.exists():
                        path.unlink()
                    ok = not path.exists()
            except BaseException as exc:  # noqa: BLE001 - one file's failure
                # (of ANY kind, including a KeyboardInterrupt arriving
                # exactly while this entry is mid-copy) must not stop the
                # loop before the next file is attempted — that's the
                # entire point of this method, so nothing may skip a
                # still-unrestored file. Deliberately not re-raised here:
                # the caller (run_once()'s finally / the signal handler)
                # decides whether to propagate the interruption AFTER
                # every file has had its turn.
                error = exc
            results.append({
                "tag": tag, "path": path, "backup": backup, "existed": existed,
                "ok": ok, "error": error,
            })
        self._restored = True
        self._results = results
        return results


def print_restore_report(results: list[dict]) -> bool:
    print()
    print("--- Restore report ---")
    all_ok = True
    for r in results:
        state = "restored" if r["existed"] else "removed (did not exist before)"
        status = "OK" if r["ok"] else "FAILED"
        if not r["ok"]:
            all_ok = False
        print(f"  [{status}] {r['tag']}: {r['path']} ({state})"
              + (f" -- error: {r['error']}" if r["error"] else ""))
    if not all_ok:
        print()
        print("!" * 70)
        print("! RESTORE DID NOT FULLY SUCCEED. Manual recovery needed.")
        print("! Your original files are preserved at these backup paths:")
        for r in results:
            if not r["ok"] and r["existed"]:
                print(f"!   cp '{r['backup']}' '{r['path']}'")
        print("!" * 70)
    else:
        print("All files restored and verified byte-for-byte.")
        # Only delete backups once every one of them is confirmed
        # byte-identical to the restored file — a failed/partial restore
        # above always keeps its backups (see the "!!!" block), since
        # those are the only path back to the user's real data.
        for r in results:
            if r["existed"] and r["backup"].exists():
                r["backup"].unlink()
        print("Backup files removed (restore verified, no longer needed).")
    return all_ok


# --------------------------------------------------------------------------
# Process management
# --------------------------------------------------------------------------

def pids_matching(pattern: str) -> "list[int]":
    result = subprocess.run(["pgrep", "-f", pattern], capture_output=True, text=True)
    if result.returncode != 0:
        return []
    return [int(p) for p in result.stdout.split() if p.strip().isdigit()]


def process_home(pid: int) -> "Path | None":
    """The home `pid` is rooted at, read from its actual environment.

    `ps -Eww` prints a process's environment for processes owned by the
    same user, which is what lets this script tell "an instance sharing my
    files" apart from "the user's real instance, which I must not touch".
    Returns None when the environment can't be read (a foreign or exited
    process) — treated by callers as "not mine", the safe direction.
    """
    result = subprocess.run(["ps", "-Eww", "-p", str(pid), "-o", "command="],
                            capture_output=True, text=True)
    if result.returncode != 0:
        return None
    for token in result.stdout.split():
        if token.startswith("QUIKTERM_HOME="):
            value = token.split("=", 1)[1].strip()
            return Path(value).expanduser() if value else None
    # No override in its environment: that instance resolves the passwd
    # home, whatever $HOME it was launched with.
    return passwd_home()


def instances_sharing_our_home() -> "list[int]":
    """QuikTerm pids rooted at the same home as this run.

    Only these matter. The original check refused to run whenever ANY
    QuikTerm process existed, which is right when this script operates on
    the real `~` (it would tear down live work) but wrong under
    `QUIKTERM_HOME`: an instance rooted elsewhere shares no config, no
    session store, no token and no control socket with us, and killing or
    refusing because of it would be a false positive. Comparing resolved
    homes keeps the original protection exactly where it applied before —
    with no override set, `process_home` returns the real home for every
    instance and this behaves identically to the old check.
    """
    ours = HOME.resolve()
    shared = []
    for pid in pids_matching(APP_PROCESS_PATTERN):
        home = process_home(pid)
        if home is not None and home.resolve() == ours:
            shared.append(pid)
    return shared


def already_running() -> bool:
    return len(instances_sharing_our_home()) > 0


def force_kill_stray_processes(baseline_relays: "set[int]") -> None:
    """Self-test-only safety net: the `quit_app` injection mode means
    `run_once()` never actually signals the real process it launched (the
    injected exception fires before `proc.send_signal(...)` runs at all).
    Bypasses `quit_app` entirely and kills by pattern so a self-test run
    never leaves a live QuikTerm/QuikTermRelay process behind between
    iterations — cheap no-op when nothing matches.

    Scoped to instances rooted at OUR home, and to relays spawned after
    `baseline_relays` was captured. It used to kill every QuikTerm and
    every QuikTermRelay on the machine by pattern, which under
    `QUIKTERM_HOME` would kill the user's real session — including every
    shell running in it — as a side effect of a test tidying up."""
    for pid in instances_sharing_our_home():
        try:
            os.kill(pid, signal.SIGKILL)
        except (ValueError, ProcessLookupError):
            pass
    for pid in find_relay_pids(baseline_relays):
        try:
            os.kill(pid, signal.SIGKILL)
        except (ValueError, ProcessLookupError):
            pass
    time.sleep(1)


def find_relay_pids(baseline: "set[int] | None" = None) -> "list[int]":
    """Relay pids that appeared after `baseline` was captured.

    Relays are re-parented to launchd once the app that spawned them dies,
    so "is it a descendant of the app we launched?" stops being answerable
    at exactly the moment the orphan check needs it. A pid snapshot taken
    before launch does stay answerable, and it also keeps the user's own
    long-running relays (20 of them, on a machine with a live instance)
    from being counted as orphans of this run."""
    current = set(pids_matching("QuikTermRelay"))
    if baseline is not None:
        current -= baseline
    return sorted(current)


def quit_app(proc: "subprocess.Popen | None", baseline_relays: "set[int]",
             timeout: float = 10.0) -> None:
    if _INJECT_FAILURE == "quit_app":
        # Simulates the real TOCTOU hazard this guards against: the app
        # exits on its own (crash, user quit) between our poll() check and
        # send_signal()/kill(), which can raise ProcessLookupError from
        # right here — this is not a hypothetical, it's a documented race
        # in subprocess signal delivery.
        raise RuntimeError("[self-test] injected failure in quit_app "
                           "(simulates a TOCTOU ProcessLookupError)")
    if proc is None:
        return
    if proc.poll() is not None:
        return  # already exited
    proc.send_signal(signal.SIGTERM)
    if _INJECT_FAILURE == "sigint_during_quit_wait":
        # Fires a REAL SIGINT at our own process shortly after entering the
        # blocking wait below — reproduces "an impatient user hits Ctrl-C
        # while the script is waiting for QuikTerm to quit" using an actual
        # OS signal, so this exercises the real installed SIGINT handler
        # (see run_once()) rather than a synthetic stand-in for it.
        threading.Timer(0.3, lambda: os.kill(os.getpid(), signal.SIGINT)).start()
    try:
        proc.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        print(f"WARNING: QuikTerm (pid {proc.pid}) didn't exit within "
              f"{timeout}s of SIGTERM, sending SIGKILL")
        proc.kill()
        proc.wait(timeout=5)
    time.sleep(1)  # let async pty/relay teardown finish
    relay_pids = find_relay_pids(baseline_relays)
    check("7. quikterm process exited", proc.poll() is not None,
          f"poll()={proc.poll()}")
    check("7. no orphan QuikTermRelay processes after quit",
          len(relay_pids) == 0, f"still running: {relay_pids}")


# --------------------------------------------------------------------------
# RFC 6455 WebSocket client
# --------------------------------------------------------------------------

class WS:
    def __init__(self, host: str, port: int, path: str = "/ws", timeout: float = 10.0):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        self.sock.settimeout(timeout)
        key = base64.b64encode(os.urandom(16)).decode()
        req = (
            f"GET {path} HTTP/1.1\r\n"
            f"Host: {host}:{port}\r\n"
            f"Upgrade: websocket\r\n"
            f"Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\n"
            f"Sec-WebSocket-Version: 13\r\n"
            f"\r\n"
        )
        self.sock.sendall(req.encode())
        resp = b""
        while b"\r\n\r\n" not in resp:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise RuntimeError("connection closed during handshake")
            resp += chunk
        header, _, rest = resp.partition(b"\r\n\r\n")
        status_line = header.split(b"\r\n", 1)[0]
        if b"101" not in status_line:
            raise RuntimeError(f"bad handshake: {status_line!r}")
        expected_accept = base64.b64encode(
            hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()
        ).decode()
        assert expected_accept.encode() in header, "Sec-WebSocket-Accept mismatch"
        self._buf = bytearray(rest)
        # Terminal bytes seen while waiting for a control reply, kept per
        # stream instead of dropped. Waiting for stream 1's `attached` means
        # reading past stream 0's replay, and discarding it there would make
        # "did stream 0 replay its scrollback?" unanswerable a moment later —
        # the frames are gone. `collect_streams` drains this first.
        self.spill: "dict[int, bytes]" = {}
        # Server sends a `hello` text frame immediately on open
        # (RemoteBroker.open -> connection.send(.hello(version: 2))) —
        # consume it here so callers don't have to special-case it. Kept on
        # the instance so a check can assert the advertised version.
        self.hello = self.recv_text()

    def send_frame(self, opcode: int, payload: bytes) -> None:
        mask_key = os.urandom(4)
        masked = bytes(b ^ mask_key[i % 4] for i, b in enumerate(payload))
        header = bytes([0x80 | opcode])
        length = len(payload)
        if length < 126:
            header += bytes([0x80 | length])
        elif length < 65536:
            header += bytes([0x80 | 126]) + struct.pack(">H", length)
        else:
            header += bytes([0x80 | 127]) + struct.pack(">Q", length)
        self.sock.sendall(header + mask_key + masked)

    def send_text(self, obj: dict) -> None:
        self.send_frame(0x1, json.dumps(obj).encode())

    def send_binary(self, data: bytes) -> None:
        self.send_frame(0x2, data)

    def _fill(self, n: int) -> None:
        while len(self._buf) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise RuntimeError("connection closed while reading")
            self._buf.extend(chunk)

    def recv_frame(self, timeout: float = 10.0) -> tuple[int, bytes]:
        self.sock.settimeout(timeout)
        # Ensure we have at least 2 header bytes.
        self._fill(2)
        b0, b1 = self._buf[0], self._buf[1]
        opcode = b0 & 0x0F
        length = b1 & 0x7F
        offset = 2
        if length == 126:
            self._fill(4)
            length = struct.unpack(">H", bytes(self._buf[2:4]))[0]
            offset = 4
        elif length == 127:
            self._fill(10)
            length = struct.unpack(">Q", bytes(self._buf[2:10]))[0]
            offset = 10
        # server frames are never masked (per WebSocketCodec.swift)
        self._fill(offset + length)
        payload = bytes(self._buf[offset:offset + length])
        del self._buf[:offset + length]
        return opcode, payload

    def recv_text(self, timeout: float = 10.0) -> dict:
        opcode, payload = self.recv_frame(timeout)
        assert opcode == 0x1, f"expected text frame, got opcode {opcode}: {payload!r}"
        return json.loads(payload.decode())

    def recv_message(self, want_type: str, timeout: float = 10.0,
                     predicate=None) -> "dict | None":
        """Reads frames until a TEXT frame of type `want_type` arrives
        (and, if given, `predicate(obj)` is true), silently discarding
        binary frames and non-matching text frames along the way.

        Once a connection is authed, RemoteBroker can push an unsolicited
        `sessions` broadcast at ANY time via `RemoteServer.tabsChanged()`
        — e.g. a pane's shell emitting an OSC 7 pwd update shortly after
        startup — racing whatever reply we're actually waiting for (the
        ack to our own `attach`/`list`/`create-tab`). A real browser
        client has to tolerate this interleaving; assuming "the next text
        frame is always the reply to what I just sent" is a genuine bug
        in this test client, not a hypothetical — it was caught by a
        second full run of this exact script flaking on step 4 with a
        `sessions` frame where `attached` was expected."""
        deadline = time.time() + timeout
        while time.time() < deadline:
            opcode, payload = self.recv_frame(timeout=max(0.05, deadline - time.time()))
            if opcode != 0x1:
                continue
            obj = json.loads(payload.decode())
            if obj.get("type") == want_type and (predicate is None or predicate(obj)):
                return obj
        return None

    def recv_binary_containing(self, marker: bytes, timeout: float = 10.0,
                               max_frames: int = 50) -> "bytes | None":
        """Reads frames until a binary frame's payload contains `marker`,
        or `max_frames`/timeout is exceeded. Terminal output can arrive in
        several frames (echo, prompt redraw, etc.), so this doesn't assume
        the marker is in the very next frame."""
        deadline = time.time() + timeout
        collected = b""
        for _ in range(max_frames):
            remaining = deadline - time.time()
            if remaining <= 0:
                break
            opcode, payload = self.recv_frame(timeout=remaining)
            if opcode == 0x2:
                collected += payload
                if marker in collected:
                    return collected
        return collected if marker in collected else None

    def drain_until_quiet(self, quiet: float = 1.5, timeout: float = 15.0) -> int:
        """Reads and discards frames until none arrive for `quiet` seconds.

        A fence for the ordering check in step 4c. Terminal output for a
        command arrives as several frames (echo, output, prompt redraw), and
        `recv_binary_containing` returns as soon as it spots its marker — so
        the rest are still queued on the socket. Without this fence, those
        leftovers get counted as "binary frames that preceded the ack" on the
        NEXT attach, which measures nothing about ordering.

        Safe to time out mid-frame: `_fill` leaves whatever it read in
        `self._buf`, and the next `recv_frame` re-parses from the start of
        that buffer."""
        drained = 0
        self.spill = {}  # an explicit fence discards spill too, by definition
        deadline = time.time() + timeout
        while time.time() < deadline:
            try:
                self.recv_frame(timeout=quiet)
                drained += 1
            except (socket.timeout, OSError):
                return drained
        return drained

    # --- protocol v2: binary frames carry a one-byte stream id prefix ------
    #
    # Both directions. Everything after that first byte is terminal data, so
    # a single socket carries every pane of a split tab at once and the
    # prefix is what says which pane a byte belongs to. Sending an
    # unprefixed frame (what v1 did) silently addresses whichever stream
    # happens to match its first byte.

    def send_stream(self, stream_id: int, data: bytes) -> None:
        self.send_binary(bytes([stream_id]) + data)

    def collect_streams(self, markers: "dict[int, bytes]",
                        timeout: float = 20.0) -> "dict[int, bytes]":
        """Reads until every stream in `markers` has shown its marker.

        Returns the bytes accumulated PER STREAM, demultiplexed by the
        prefix — so a caller can assert both that a marker arrived on the
        stream it was typed into and that it did NOT arrive on any other,
        which is the whole point of multiplexing and is invisible to a test
        that only concatenates everything it receives.
        """
        collected: "dict[int, bytes]" = {sid: b"" for sid in markers}
        for sid, data in self.spill.items():
            collected[sid] = collected.get(sid, b"") + data
        self.spill = {}
        if all(markers[s] in collected.get(s, b"") for s in markers):
            return collected
        deadline = time.time() + timeout
        while time.time() < deadline:
            remaining = deadline - time.time()
            try:
                opcode, payload = self.recv_frame(timeout=max(0.05, remaining))
            except (socket.timeout, OSError):
                break
            if opcode != 0x2 or not payload:
                continue
            sid, data = payload[0], payload[1:]
            collected.setdefault(sid, b"")
            collected[sid] += data
            if all(markers[s] in collected.get(s, b"") for s in markers):
                break
        return collected

    def attach_stream(self, stream_id: int, target: str,
                      cols: int = 80, rows: int = 24) -> "tuple[bool, int]":
        """Attaches `target` on `stream_id` and reports whether the
        `attached` ack arrived before any binary frame for that stream.

        The ordering is load-bearing: panes.js opens each stream gated and
        drops bytes until its own ack, so a replay that beats the ack is
        discarded and the pane renders blank forever (a shell sitting at a
        prompt emits nothing further). Counted PER STREAM — a shared counter
        would let stream 1's replay excuse stream 0's ordering bug.

        @returns (ack_seen, binary_frames_for_this_stream_before_the_ack)
        """
        self.send_text({"type": "attach", "target": target, "streamId": stream_id,
                        "cols": cols, "rows": rows})
        early = 0
        deadline = time.time() + 10
        while time.time() < deadline:
            try:
                opcode, payload = self.recv_frame(timeout=max(0.05, deadline - time.time()))
            except (socket.timeout, OSError):
                break
            if opcode == 0x1:
                obj = json.loads(payload.decode())
                if obj.get("type") == "attached" and obj.get("streamId") == stream_id:
                    return True, early
                continue  # `sessions` broadcasts and other streams' acks interleave
            if opcode == 0x2 and payload:
                if payload[0] == stream_id:
                    early += 1
                # Kept, not dropped: this is another stream's replay landing
                # while we wait, and it is exactly what the caller checks next.
                self.spill[payload[0]] = self.spill.get(payload[0], b"") + payload[1:]
        return False, early

    def close(self) -> None:
        try:
            self.sock.close()
        except OSError:
            pass


def control_cli(app_binary: Path, *args: str) -> "tuple[int, str]":
    """Runs the bundled `QuikTermCLI` against the instance rooted at HOME.

    QUIKTERM_HOME is passed explicitly so the CLI finds the scratch
    instance's control socket rather than the real user's — see
    QuikPaths.controlSocket.
    """
    cli = app_binary.parent / "QuikTermCLI"
    env = dict(os.environ)
    env["QUIKTERM_HOME"] = str(HOME)
    result = subprocess.run([str(cli), *args], capture_output=True, text=True,
                            env=env, timeout=20)
    return result.returncode, (result.stdout + result.stderr).strip()


def pty_grid(app_binary: Path, pane: str) -> "tuple[int, int] | None":
    """The pane's REAL pty winsize, as `(rows, cols)`, or None.

    Read by running `stty size` in the pane rather than by trusting any
    number the app reports about itself: `resize_policy` exists to control
    what is programmed into the kernel with TIOCSWINSZ, and `stty` is the
    only observer that reads it back from there. `PaneInfo.width/height`
    would not do — those are the AppKit view's frame in points, which is an
    *input* to the local grid, not the grid the shell sees.
    """
    rc, out = control_cli(app_binary, "run", pane, "stty size", "--wait")
    if rc != 0:
        return None
    # `run --wait` returns the whole rendered screen; the size is the line
    # after the echoed command. Scanning from the end picks up this run's
    # output rather than an earlier one still on screen.
    for line in reversed(out.splitlines()):
        parts = line.split()
        if len(parts) == 2 and all(p.isdigit() for p in parts):
            return int(parts[0]), int(parts[1])
    return None


def panel(app_binary: Path, action: str) -> "str | None":
    """Drives the desktop panel; returns "shown"/"hidden", or None on error."""
    rc, out = control_cli(app_binary, "panel", action)
    return out.strip() if rc == 0 else None


def read_both_panes_settled(app_binary: Path, pane_a: str, marker_a: str,
                            pane_b: str, marker_b: str,
                            timeout: float = 20.0, settle: float = 1.0
                            ) -> "tuple[int, str, int, str]":
    """`read`s both panes once each has rendered its own marker, plus a settle.

    A pane's screen is the desktop's RENDERED surface, which lags the pty by
    an unbounded amount — a pane created moments earlier by `split` can still
    be reporting an empty screen while its pty has already echoed. Polling
    for each pane's own marker removes that lag from the positive half of the
    assertion.

    The `settle` re-read then protects the negative half. Stopping the moment
    both own-markers appear would let "the other pane's marker has not
    rendered YET" masquerade as "the other pane never received it", so a real
    cross-pane write could slip through unseen. Waiting a beat longer and
    re-reading means the absence is asserted against a screen that has had
    time to show a leak if one existed.

    @returns (rc_a, screen_a, rc_b, screen_b) — rc's included so the caller
             asserts the reads actually succeeded rather than treating an
             error string as an innocent screen.
    """
    deadline = time.time() + timeout
    rc_a, screen_a = control_cli(app_binary, "read", pane_a)
    rc_b, screen_b = control_cli(app_binary, "read", pane_b)
    while time.time() < deadline:
        if rc_a == 0 and rc_b == 0 and marker_a in screen_a and marker_b in screen_b:
            break
        time.sleep(0.25)
        rc_a, screen_a = control_cli(app_binary, "read", pane_a)
        rc_b, screen_b = control_cli(app_binary, "read", pane_b)
    time.sleep(settle)
    rc_a, screen_a = control_cli(app_binary, "read", pane_a)
    rc_b, screen_b = control_cli(app_binary, "read", pane_b)
    return rc_a, screen_a, rc_b, screen_b


def find_split(node: "dict | None") -> "dict | None":
    """The first `split` node anywhere in a layout tree, or None."""
    if not isinstance(node, dict):
        return None
    if "split" in node:
        return node["split"]
    return None


def layout_leaves(node: "dict | None") -> "list[str]":
    """Every leaf's pane id, left-to-right / top-to-bottom."""
    if not isinstance(node, dict):
        return []
    if "leaf" in node:
        pane = node["leaf"].get("pane")
        return [pane] if pane else []
    split = node.get("split")
    if not isinstance(split, dict):
        return []
    return layout_leaves(split.get("first")) + layout_leaves(split.get("second"))


# --------------------------------------------------------------------------
# Protocol checks
# --------------------------------------------------------------------------

def wait_for_http_ready(host: str, port: int, timeout: float = 20.0) -> bool:
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            with urllib.request.urlopen(f"http://{host}:{port}/", timeout=2) as resp:
                if resp.status == 200:
                    return True
        except Exception:
            pass
        time.sleep(0.25)
    return False


def run_protocol_checks(host: str, port: int, app_binary: Path) -> None:
    if _INJECT_FAILURE == "protocol_checks":
        # Simulates the checks themselves blowing up mid-run (bad
        # response, protocol assertion, network hiccup) AFTER the app is
        # already live — the scenario the try/finally around app
        # launch+checks exists to protect against.
        raise RuntimeError("[self-test] injected failure in protocol_checks")
    if _INJECT_FAILURE == "sigterm_mid_run":
        # Reproduces a real SIGTERM arriving mid-run (a process manager, CI
        # timeout, or a plain `kill` from another terminal — not Ctrl-C)
        # using an actual OS signal against our own installed SIGTERM
        # handler (see run_once()), not a synthetic exception standing in
        # for one. `time.sleep` is a blocking call, which is one of the
        # points the interpreter reliably checks for and dispatches a
        # pending signal, so the handler fires during it.
        os.kill(os.getpid(), signal.SIGTERM)
        time.sleep(2)
    # --- Step 1: HTTP GET / -> 200 with client HTML ---
    req = urllib.request.Request(f"http://{host}:{port}/")
    with urllib.request.urlopen(req, timeout=10) as resp:
        code = resp.status
        body = resp.read().decode("utf-8", errors="replace")
    check("1. GET / returns 200", code == 200, f"got {code}")
    check("1. GET / body contains client HTML",
          "<html" in body.lower() and "quikterm" in body.lower(),
          f"body head: {body[:120]!r}")

    # --- Bootstrap: trigger token-file creation + prove wrong-token rejection (step 6a) ---
    # RemoteAuth.token() is lazy — the token file does not exist until the
    # first auth attempt (successful or not) calls verify(), which calls
    # token() internally. This first connection's failed auth is itself a
    # valid instance of step 6 (fresh connection, garbage token -> error,
    # no attach possible); a second, independent instance of step 6 is run
    # again below once the real token is known, for a cleaner assertion.
    boot = WS(host, port)
    boot.send_text({"type": "auth", "token": "bootstrap-wrong-token"})
    msg = boot.recv_text()
    check("6a. bootstrap wrong-token auth rejected (error frame)",
          msg.get("type") == "error", f"got {msg}")
    boot.send_text({"type": "attach", "streamId": 0, "cols": 80, "rows": 24})
    msg2 = boot.recv_text()
    check("6a. attach on unauthenticated connection rejected",
          msg2.get("type") == "error" and msg2.get("code") == "unauthorized", f"got {msg2}")
    boot.close()

    check("2. token file exists after bootstrap auth attempt", TOKEN_PATH.exists())
    token = TOKEN_PATH.read_text().strip()
    check("2. token is non-empty", len(token) > 0)

    # --- Step 3: real auth + list ---
    ws = WS(host, port)
    ws.send_text({"type": "auth", "token": token})
    authed_msg = ws.recv_text()
    check("3. auth with real token -> authed", authed_msg.get("type") == "authed", f"got {authed_msg}")
    # RemoteBroker's auth handler pushes an unsolicited `sessions` frame
    # right after `authed` (see RemoteBroker.handleText's .auth case).
    # From here on, ANY text frame we wait for can legitimately be preceded
    # by further unsolicited `sessions` broadcasts too — e.g. a pane's
    # shell emitting an OSC 7 pwd update fires `AppDelegate.
    # surfacePwdChanged` -> `remoteServer?.tabsChanged()` -> a fresh
    # broadcast to every authed connection, asynchronously, whenever it
    # happens to occur. `recv_message` tolerates that interleaving instead
    # of assuming "the next frame is always the direct reply."
    auto_sessions_msg = ws.recv_message("sessions", timeout=10)
    check("3. auth success auto-pushes a sessions frame", auto_sessions_msg is not None,
          f"got {auto_sessions_msg}")

    ws.send_text({"type": "list"})
    sessions_msg = ws.recv_message("sessions", timeout=10)
    check("3. list -> sessions frame", sessions_msg is not None, f"got {sessions_msg}")
    tabs = (sessions_msg or {}).get("tabs", [])
    check("3. sessions has at least one tab", len(tabs) >= 1, f"tabs={tabs}")
    pane_id = None
    for tab in tabs:
        panes = tab.get("panes", [])
        if panes:
            pane_id = panes[0]["id"]
            break
    check("3. found a pane id in sessions", pane_id is not None, f"tabs={tabs}")

    check("3. hello advertises protocol version 2",
          ws.hello.get("version") == 2, f"hello={ws.hello}")

    # --- Step 3b: split a tab via the control CLI, then read the layout back --
    # The `layout` tree is what the browser renders splits from; before v2 it
    # did not exist on the wire at all and every pane showed up as a flat
    # button. Splitting through the CLI (rather than fabricating a session
    # file) means the tree is produced by the live PaneSplitView the desktop
    # is actually showing, ratio included.
    rc, out = control_cli(app_binary, "split", pane_id, "right", "--name", "watcher")
    check("3b. control CLI split succeeded", rc == 0, f"rc={rc} out={out!r}")

    ws.send_text({"type": "list"})
    split_sessions = ws.recv_message(
        "sessions", timeout=10,
        predicate=lambda obj: any(find_split(t.get("layout")) for t in obj.get("tabs", [])))
    check("3b. sessions carries a split layout after the split",
          split_sessions is not None, f"got {split_sessions}")

    split_tab = None
    for tab in (split_sessions or {}).get("tabs", []):
        if find_split(tab.get("layout")):
            split_tab = tab
            break
    split = find_split((split_tab or {}).get("layout"))
    check("3b. the split node names both children", split is not None
          and isinstance(split.get("first"), dict) and isinstance(split.get("second"), dict),
          f"split={split}")
    check("3b. `right` produces a side-by-side split",
          bool((split or {}).get("sideBySide")), f"split={split}")
    ratio = (split or {}).get("ratio")
    check("3b. the split carries a live ratio strictly between 0 and 1",
          isinstance(ratio, (int, float)) and 0 < ratio < 1, f"ratio={ratio}")

    leaves = layout_leaves((split_tab or {}).get("layout"))
    check("3b. the layout tree has exactly two leaves", len(leaves) == 2, f"leaves={leaves}")
    pane_ids = {p["id"] for p in (split_tab or {}).get("panes", [])}
    check("3b. every layout leaf names a pane that `sessions` also lists",
          set(leaves) <= pane_ids and len(leaves) == 2, f"leaves={leaves} panes={pane_ids}")
    titles = {p.get("title") for p in (split_tab or {}).get("panes", [])}
    check("3b. the named pane's custom title reaches the client",
          "watcher" in titles, f"titles={titles}")

    pane_a, pane_b = (leaves + [None, None])[:2]

    # --- Step 4: TWO panes of one tab, one socket, streams 0 and 1 ----------
    # The v2 headline: a split tab streams both panes live over a single
    # connection, addressed by a one-byte prefix. Attaching both here and
    # asserting each marker comes back on its own stream — and on no other —
    # is what distinguishes real multiplexing from "the last attach wins",
    # which is what v1 did and what a single-stream test cannot tell apart.
    ack_a, early_a = ws.attach_stream(0, pane_a)
    ack_b, early_b = ws.attach_stream(1, pane_b)
    check("4. first pane attached on stream 0", ack_a)
    check("4. second pane attached on stream 1 over the SAME socket", ack_b)
    check("4. stream 0's ack precedes every binary frame for stream 0",
          early_a == 0, f"{early_a} early frame(s)")
    check("4. stream 1's ack precedes every binary frame for stream 1",
          early_b == 0, f"{early_b} early frame(s)")

    stamp = f"{os.getpid()}-{int(time.time())}"
    marker_a = f"remote-e2e-A-{stamp}"
    marker_b = f"remote-e2e-B-{stamp}"
    ws.send_stream(0, f"echo {marker_a}\n".encode())
    ws.send_stream(1, f"echo {marker_b}\n".encode())
    streams = ws.collect_streams({0: marker_a.encode(), 1: marker_b.encode()}, timeout=25)

    check("4. stream 0 echoed its own marker (browser->server->broker->pty->shell->back)",
          marker_a.encode() in streams.get(0, b""), f"marker={marker_a!r} not seen on stream 0")
    check("4. stream 1 echoed its own marker independently",
          marker_b.encode() in streams.get(1, b""), f"marker={marker_b!r} not seen on stream 1")
    check("4. stream 0 never carried the other pane's output",
          marker_b.encode() not in streams.get(0, b""),
          "pane B's marker leaked onto stream 0")
    check("4. stream 1 never carried the other pane's output",
          marker_a.encode() not in streams.get(1, b""),
          "pane A's marker leaked onto stream 1")

    # A marker typed into pane A must also not have reached pane B's shell —
    # stream isolation on the wire would still be wrong if both writes landed
    # on the same pty. `read` asks the desktop what each pane's screen holds.
    #
    # This MUST wait for a condition rather than read immediately.
    # `collect_streams` above returns the instant both markers appear on the
    # wire, and that happens at the pty's *echo of the typed characters* —
    # before the shell has even run the command, and well before the
    # desktop's surfaces have rendered it. Reading straight away caught pane
    # B's freshly-split surface with a completely empty screen (measured:
    # len 0 at t=0.02s, both panes correct at t=0.55s), which is a race in
    # this script, not a leak. So: poll until each pane shows its OWN
    # marker, then settle and re-read before asserting the other's ABSENCE —
    # a negative assertion made against a screen that simply has not caught
    # up yet would pass for the wrong reason and hide a genuine leak.
    rc_a, screen_a, rc_b, screen_b = read_both_panes_settled(
        app_binary, pane_a, marker_a, pane_b, marker_b)
    check("4. each pane's own shell ran only its own command",
          rc_a == 0 and rc_b == 0 and marker_a in screen_a and marker_b in screen_b
          and marker_b not in screen_a and marker_a not in screen_b,
          f"rc_a={rc_a} rc_b={rc_b} A-has-A={marker_a in screen_a} "
          f"B-has-B={marker_b in screen_b} A-has-B={marker_b in screen_a} "
          f"B-has-A={marker_a in screen_b}")

    # --- Step 4c: per-stream re-attach ordering ----------------------------
    # `attached` MUST precede that stream's replay: panes.js opens each
    # stream gated and drops bytes until its own ack, so a replay arriving
    # first is discarded and the pane renders blank forever (a shell at a
    # prompt emits nothing further). Asserted per stream and on a RE-attach,
    # so both panes are guaranteed to have output in their rings already.
    #
    # Fence first: step 4 stopped reading the moment it had both markers, so
    # the tail of those commands (prompt redraw, etc.) is still on the
    # socket. Those frames predate the detach and say nothing about attach
    # ordering — counting them would just re-measure the known, pre-existing
    # trailing-sink-callback residual (PtySession.removeSink is async).
    ws.drain_until_quiet()
    ws.send_text({"type": "detach", "streamId": 0})
    ws.send_text({"type": "detach", "streamId": 1})
    ws.drain_until_quiet()

    re_ack_a, re_early_a = ws.attach_stream(0, pane_a)
    check("4c. stream 0 re-attach -> attached ack received", re_ack_a)
    check("4c. stream 0's ack precedes its replay "
          "(panes.js's per-stream gate would discard the scrollback otherwise)",
          re_early_a == 0, f"{re_early_a} binary frame(s) arrived before the ack")

    re_ack_b, re_early_b = ws.attach_stream(1, pane_b)
    check("4c. stream 1 re-attach -> attached ack received", re_ack_b)
    check("4c. stream 1's ack precedes its OWN replay, independently of stream 0",
          re_early_b == 0, f"{re_early_b} binary frame(s) arrived before the ack")

    replayed = ws.collect_streams({0: marker_a.encode(), 1: marker_b.encode()}, timeout=20)
    check("4c. each stream's replay carries that pane's own scrollback",
          marker_a.encode() in replayed.get(0, b"")
          and marker_b.encode() in replayed.get(1, b""),
          "a pane that has produced output replayed without its marker")

    # --- Step 4d: palette-list returns the three groups --------------------
    ws.send_text({"type": "palette-list"})
    palette = ws.recv_message("palette", timeout=10)
    check("4d. palette-list -> palette frame", palette is not None, f"got {palette}")
    for group in ("commands", "savedTabs", "actions"):
        check(f"4d. palette payload carries a `{group}` group",
              isinstance((palette or {}).get(group), list), f"got {(palette or {}).get(group)!r}")
    action_ids = {a.get("id") for a in (palette or {}).get("actions", [])}
    check("4d. Reload Config is offered as an action",
          "reload-config" in action_ids, f"actions={action_ids}")
    # Destructive app actions are deliberately not exposed remotely.
    check("4d. quit/hide/edit-config are NOT exposed remotely",
          not (action_ids & {"quit", "hide-panel", "edit-config"}), f"actions={action_ids}")

    # --- Step 4e: fs-list ordering -----------------------------------------
    # Directories first, then case-insensitively by name — the desktop tree's
    # order. Case matters: a plain sort would put "Zeta" before "alpha".
    fixture = HOME / "fs-list-fixture"
    shutil.rmtree(fixture, ignore_errors=True)
    (fixture / "alpha").mkdir(parents=True)
    (fixture / "Zeta").mkdir()
    (fixture / "apple.txt").write_text("a")
    (fixture / "Beta.txt").write_text("b")
    try:
        ws.send_text({"type": "fs-list", "path": str(fixture)})
        listing = ws.recv_message("fs-listing", timeout=10)
        check("4e. fs-list -> fs-listing frame", listing is not None, f"got {listing}")
        entries = (listing or {}).get("entries", [])
        check("4e. fs-listing names the directory it listed",
              (listing or {}).get("path") == str(fixture), f"path={(listing or {}).get('path')!r}")
        check("4e. fs-listing reports a parent to navigate up to",
              (listing or {}).get("parent") == str(HOME), f"parent={(listing or {}).get('parent')!r}")
        check("4e. fs-list returns directories first, then case-insensitively by name",
              [e.get("name") for e in entries] == ["alpha", "Zeta", "apple.txt", "Beta.txt"],
              f"entries={[e.get('name') for e in entries]}")
        check("4e. fs-listing flags which entries are directories",
              [e.get("dir") for e in entries] == [True, True, False, False],
              f"dirs={[e.get('dir') for e in entries]}")

        ws.send_text({"type": "fs-list", "path": str(fixture / "no-such-dir")})
        fs_err = ws.recv_message("error", timeout=10)
        check("4e. fs-list on a missing path answers error{code:fs}",
              (fs_err or {}).get("code") == "fs", f"got {fs_err}")
        # The connection must survive it — the overlay shows the message and
        # stays usable rather than the whole client being dropped.
        ws.send_text({"type": "fs-list", "path": str(fixture)})
        after_err = ws.recv_message("fs-listing", timeout=10)
        check("4e. the connection survives an fs error", after_err is not None,
              f"got {after_err}")
    finally:
        shutil.rmtree(fixture, ignore_errors=True)

    # --- Step 5: create-tab -> new sessions broadcast with one more tab ---
    before_count = len(tabs)
    ws.send_text({"type": "create-tab"})
    # Any unrelated `sessions` broadcast that races this one still has the
    # OLD tab count, so the predicate — not just the frame type — decides
    # whether we've seen the right one; recv_message keeps reading past a
    # same-type-but-wrong-count frame instead of accepting the first match.
    sessions_after = ws.recv_message(
        "sessions", timeout=10,
        predicate=lambda obj: len(obj.get("tabs", [])) == before_count + 1)
    new_tab_count = len(sessions_after["tabs"]) if sessions_after else None
    check("5. create-tab -> sessions frame with one more tab",
          new_tab_count == before_count + 1, f"before={before_count} after={new_tab_count}")

    # --- Step 7: hello carries the configured leader key --------------------
    # The client picks its prefix key out of `hello`; without this the
    # browser would keep using its compiled-in default and `leader_key`
    # would be a config option that does nothing.
    check("7. hello frame carries a leaderKey",
          isinstance(ws.hello, dict) and "leaderKey" in ws.hello, f"hello={ws.hello}")
    check(f"7. hello.leaderKey is the CONFIGURED {E2E_LEADER_KEY!r}, not the default",
          (ws.hello or {}).get("leaderKey") == E2E_LEADER_KEY, f"hello={ws.hello}")

    # --- Step 7b: sessions carries the window edge --------------------------
    # The strip is drawn on the side opposite the edge, so this one field
    # is the difference between the browser matching the desktop's vertical
    # tab bar and rendering a horizontal one that matches nothing.
    ws.send_text({"type": "list"})
    edge_msg = ws.recv_message("sessions", timeout=10)
    check("7b. sessions frame carries a top-level edge",
          isinstance(edge_msg, dict) and "edge" in edge_msg,
          f"keys={sorted((edge_msg or {}).keys())}")
    check(f"7b. sessions.edge is the CONFIGURED {E2E_EDGE!r}, not the default",
          (edge_msg or {}).get("edge") == E2E_EDGE, f"edge={(edge_msg or {}).get('edge')!r}")

    # --- Step 8: resize_policy = hidden_only is honoured ---------------------
    # The bug this exists for: leaving a tablet attached made it dictate the
    # width of the terminal being read at the desk, reflowing it on connect.
    # Asserted against the real pty (see pty_grid) across a real panel
    # movement, because the whole chain — PanelController.onVisibilityChanged
    # -> applyRemoteResizePolicy -> RemoteServer -> RemoteBroker fan-out ->
    # PtySession.applyEffectiveGrid — has no unit-test coverage end to end;
    # each link is tested, the wiring between them is not.
    check("8. panel starts hidden", panel(app_binary, "status") == "hidden")

    local_grid = pty_grid(app_binary, pane_a)
    check("8. read the pane's pty grid while nothing remote is attached",
          local_grid is not None, f"got {local_grid}")

    # A grid nothing else would land on by chance, so "the remote won" can't
    # be confused with "the desktop happened to be this size".
    remote_rows, remote_cols = 43, 57
    ws.send_text({"type": "resize", "streamId": 0, "cols": remote_cols, "rows": remote_rows})
    time.sleep(1.5)
    hidden_grid = pty_grid(app_binary, pane_a)
    check("8. panel HIDDEN: the pty takes the remote client's grid",
          hidden_grid == (remote_rows, remote_cols),
          f"wanted {(remote_rows, remote_cols)}, got {hidden_grid} (local was {local_grid})")

    check("8. panel show", panel(app_binary, "show") == "shown")
    time.sleep(1.5)
    shown_grid = pty_grid(app_binary, pane_a)
    check("8. panel SHOWN: the pty leaves the remote grid for a local one",
          shown_grid is not None and shown_grid != (remote_rows, remote_cols),
          f"still {shown_grid}")

    # The remote grid must be REMEMBERED, not dropped: hiding the panel
    # hands it straight back with no reconnect and no fresh `resize`.
    check("8. panel hide", panel(app_binary, "hide") == "hidden")
    time.sleep(1.5)
    rehidden_grid = pty_grid(app_binary, pane_a)
    check("8. panel HIDDEN again: the remembered remote grid is re-applied "
          "without the client re-sending it",
          rehidden_grid == (remote_rows, remote_cols),
          f"wanted {(remote_rows, remote_cols)}, got {rehidden_grid}")

    # --- Step 6b: independent fresh-connection wrong-token rejection ---
    ws2 = WS(host, port)
    ws2.send_text({"type": "auth", "token": "still-garbage-" + token[:8]})
    err = ws2.recv_text()
    check("6b. fresh connection, garbage token -> error frame",
          err.get("type") == "error", f"got {err}")
    ws2.send_text({"type": "attach", "target": pane_a, "streamId": 0,
                   "cols": 80, "rows": 24})
    err2 = ws2.recv_text()
    check("6b. attach after failed auth is rejected, not attached",
          err2.get("type") == "error" and err2.get("code") == "unauthorized", f"got {err2}")
    ws2.close()

    ws.close()


# --------------------------------------------------------------------------
# Setup helpers
# --------------------------------------------------------------------------

def default_app_binary() -> Path:
    return Path(__file__).resolve().parent.parent / "build/QuikTerm.app/Contents/MacOS/QuikTerm"


def write_temp_session() -> None:
    SESSION_PATH.parent.mkdir(parents=True, exist_ok=True)
    SESSION_PATH.write_text(json.dumps({
        "tabs": [], "activeTabIndex": 0,
        "horizontalThickness": 300, "verticalThickness": 300,
    }))


def write_temp_config(port: int, existed_before: bool, original_text: str) -> None:
    if _INJECT_FAILURE == "write_temp_config":
        # Simulates disk-full / permission-denied / a malformed existing
        # TOML tripping the [remote]-stripping loop — raised AFTER
        # write_temp_session() has already run for real (see call order in
        # run_once()), so this also proves a partial mutation (session.json
        # overwritten, config.toml not yet touched) still restores BOTH
        # files correctly.
        raise RuntimeError("[self-test] injected failure in write_temp_config")
    CONFIG_PATH.parent.mkdir(parents=True, exist_ok=True)
    if existed_before:
        # Preserve the user's other settings; strip any pre-existing
        # [remote] table (naive but sufficient: TOML tables here are only
        # ever appended at the end by QuikConfig.tomlString(), never
        # nested) so ours is the only one that applies.
        lines = original_text.splitlines()
        out_lines = []
        in_remote = False
        for line in lines:
            if line.strip() == "[remote]":
                in_remote = True
                continue
            if in_remote and line.strip().startswith("[") and line.strip() != "[remote]":
                in_remote = False
            if in_remote:
                continue
            # `edge` is asserted on the wire below, so this file must be the
            # only thing that decides it. Left in place, the user's own
            # top-level `edge` would silently win and the assertion would be
            # testing their config rather than ours.
            if not in_remote and line.split("=")[0].strip() == "edge":
                continue
            out_lines.append(line)
        base = "\n".join(out_lines).rstrip()
    else:
        base = 'hotkey = "ctrl+`"\nscreen = "main"'
    text = (base + f'\n\nedge = "{E2E_EDGE}"\n'
            f'\n[remote]\nenabled = true\nbind = "127.0.0.1"\nport = {port}\n'
            f'resize_policy = "{E2E_RESIZE_POLICY}"\nleader_key = "{E2E_LEADER_KEY}"\n')
    CONFIG_PATH.write_text(text)


# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------

def print_banner(port: int, app_binary: Path) -> None:
    print("=" * 70)
    print("QuikTerm remote-access end-to-end test")
    print("=" * 70)
    print("This script WILL:")
    print(f"  - back up and OVERWRITE {SESSION_PATH}")
    print(f"  - back up and OVERWRITE {CONFIG_PATH}")
    print(f"  - back up (if present) {TOKEN_PATH}")
    print(f"  - launch {app_binary}")
    print(f"  - talk to it over http(s)/ws on 127.0.0.1:{port}")
    print("  - QUIT/KILL the QuikTerm process it launches when done")
    print("  - restore all backed-up files byte-for-byte in a `finally` block")
    print("=" * 70)
    print()


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int,
                        default=int(os.environ.get("QUIKTERM_E2E_PORT", DEFAULT_PORT)),
                        help=f"test port for the remote server (default {DEFAULT_PORT})")
    parser.add_argument("--app-binary", type=Path,
                        default=Path(os.environ["QUIKTERM_E2E_APP_BINARY"])
                        if "QUIKTERM_E2E_APP_BINARY" in os.environ else None,
                        help="path to the built QuikTerm executable "
                             "(default: build/QuikTerm.app/Contents/MacOS/QuikTerm "
                             "next to this script's repo root)")
    parser.add_argument("--self-test-restore", action="store_true",
                        help="internal/review use only: instead of a normal run, "
                             "injects a failure at each of five points a real run "
                             "could break at (writing the temp config, the "
                             "protocol checks, quitting the app, a real SIGINT "
                             "while waiting for the app to quit, a real SIGTERM "
                             "mid-run) and verifies the restore guarantee holds "
                             "every time — each iteration still launches the "
                             "real app.")
    return parser.parse_args()


def run_once(port: int, app_binary: Path) -> int:
    """One full backup -> mutate -> launch -> check -> quit -> restore
    cycle. Every mutation of the user's real files (`write_temp_session`,
    `write_temp_config`) happens INSIDE the `try` below, and EVERY exit
    path — a clean finish, an exception from launch/checks, or an
    exception from `quit_app` itself — reaches `backups.restore()`. See
    `self_test_restore()` for injected-failure proof of both properties."""
    PASS.clear()
    FAIL.clear()

    if already_running():
        print(f"REFUSING TO RUN: a QuikTerm instance is already using {HOME}.")
        print("This script quits whatever QuikTerm process it launches, and "
              "reuses that home's session.json/config.toml/remote-token "
              "paths — running it against a live session would attach to "
              "and tear down real work. Quit that instance first, then "
              "re-run, or set QUIKTERM_HOME to an unused directory.")
        return 2

    if not app_binary.exists():
        print(f"REFUSING TO RUN: app binary not found at {app_binary}. "
              f"Run `make app` first, or pass --app-binary.")
        return 2

    problem = home_rejection(HOME)
    if problem:
        print(f"REFUSING TO RUN: {problem}")
        print("The app validates this too and refuses to start, but catching "
              "it here means the failure is reported before anything has been "
              "backed up or overwritten.")
        return 2

    timestamp = datetime.now().strftime("%Y%m%dT%H%M%S")
    backups = BackupSet(timestamp)

    config_existed = backups.backup(CONFIG_PATH, "config.toml")
    original_config_text = CONFIG_PATH.read_text() if config_existed else ""
    backups.backup(SESSION_PATH, "session.json")
    backups.backup(TOKEN_PATH, "remote-token")

    # --- Last-resort handlers, installed immediately after the backups
    # above are captured (before any mutation) --------------------------
    #
    # `except`/`finally` only run for exceptions raised INSIDE Python
    # bytecode. A SIGINT delivered while blocked in `quit_app`'s
    # `proc.wait()` raises KeyboardInterrupt there (a real exception path
    # — the old `except Exception` below didn't catch it, since
    # KeyboardInterrupt derives from BaseException, not Exception). A
    # SIGTERM is worse: Python's default action for it terminates the
    # process immediately with NO exception raised anywhere — no
    # `finally` in the world runs for that. Installing our own handler
    # for both turns them into ordinary Python function calls instead,
    # so `backups.restore()` (idempotent — see `BackupSet`) is
    # guaranteed to run and its report guaranteed to print, no matter
    # when either signal arrives.
    def _emergency_restore(reason: str) -> bool:
        print(f"\n[{reason}] restoring backed-up files before exiting...")
        return print_restore_report(backups.restore())

    def _signal_handler(signum: int, _frame: object) -> None:
        _emergency_restore(f"signal {signal.Signals(signum).name} received")
        sys.exit(1)

    prev_sigint = signal.signal(signal.SIGINT, _signal_handler)
    prev_sigterm = signal.signal(signal.SIGTERM, _signal_handler)
    atexit.register(_emergency_restore, "atexit")

    _handlers_torn_down = False

    def _teardown_handlers() -> None:
        nonlocal _handlers_torn_down
        if _handlers_torn_down:
            return
        signal.signal(signal.SIGINT, prev_sigint)
        signal.signal(signal.SIGTERM, prev_sigterm)
        atexit.unregister(_emergency_restore)
        _handlers_torn_down = True

    print(f"Backups written with suffix .e2e-bak-{timestamp} "
          f"(only for files that existed).")
    print()

    proc: "subprocess.Popen | None" = None
    log_path = Path(f"/tmp/quikterm-e2e-{timestamp}.log")
    restore_ok = False
    # Captured before the try, because the `finally` below runs `quit_app`
    # on every path — including one where the try raised before ever
    # reaching the launch. Every relay alive at this instant belongs to
    # somebody else; only ones appearing later can be orphans of our run.
    baseline_relays = set(pids_matching("QuikTermRelay"))
    try:
        # Both mutations of the user's real files happen HERE, inside the
        # try — not before it. If either raises (disk full, permission
        # error, a malformed existing config tripping the [remote]-
        # stripping loop) or this is interrupted mid-write, the except/
        # finally below still runs and still restores.
        write_temp_session()
        write_temp_config(port, config_existed, original_config_text)

        # QUIKTERM_HOME is passed explicitly rather than inherited, so the
        # launched app roots its config, session store, remote token and
        # control socket at exactly the files this script backed up. With
        # only $HOME set the app would resolve the real home instead (see
        # `quikterm_home`), read the user's session and rebind the user's
        # control socket.
        env = dict(os.environ)
        env["QUIKTERM_HOME"] = str(HOME)
        with open(log_path, "wb") as log_file:
            proc = subprocess.Popen([str(app_binary)], stdout=log_file,
                                    stderr=log_file, env=env)
        print(f"Launched QuikTerm (pid {proc.pid}) with QUIKTERM_HOME={HOME}, "
              f"log at {log_path}")

        if not wait_for_http_ready("127.0.0.1", port, timeout=20):
            check("0. app became ready (HTTP 200) within 20s", False,
                  f"see {log_path}")
        else:
            check("0. app became ready (HTTP 200) within 20s", True)
            run_protocol_checks("127.0.0.1", port, app_binary)
    except Exception as exc:  # noqa: BLE001 - report, don't hide, restore either way
        check("0. run completed without raising", False, repr(exc))
    finally:
        # quit_app is guarded on its own: a real TOCTOU race (the app
        # exits on its own between our poll() check and send_signal/kill)
        # can raise ProcessLookupError or similar from inside quit_app —
        # if that escaped this `finally` uncaught, `backups.restore()`
        # below would never run at all. Widened to BaseException (not
        # just Exception) so a KeyboardInterrupt/SystemExit arriving
        # exactly here — e.g. our own `_signal_handler` firing from
        # inside `quit_app`'s `proc.wait()`, see the `sigint_during_
        # quit_wait` self-test mode — can't skip the restore below
        # either. Ordinary exceptions (the ProcessLookupError case) are
        # logged and swallowed, same as before, so a quit hiccup alone
        # doesn't change the process's final exit status; an actual
        # interruption (KeyboardInterrupt/SystemExit) restores, tears
        # down the handlers, and is then re-raised so the exit status
        # still reflects it instead of looking like a normal finish.
        try:
            quit_app(proc, baseline_relays)
        except BaseException as exc:  # noqa: BLE001
            print(f"WARNING: quit_app raised {exc!r} — restoring files anyway")
            if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                print_restore_report(backups.restore())
                _teardown_handlers()
                raise
        restore_ok = print_restore_report(backups.restore())
        _teardown_handlers()

    print()
    print(f"RESULT: {len(PASS)} passed, {len(FAIL)} failed")
    if FAIL:
        print("FAILED CHECKS:", FAIL)
    if not restore_ok:
        print("RESTORE FAILED — see above for manual recovery commands.")
    return 0 if (not FAIL and restore_ok) else 1


def self_test_restore(port: int, app_binary: Path) -> int:
    """Deliberately injects a failure at each of five points a real run
    could break at, and verifies — against the REAL files, by comparing
    raw bytes captured before/after, not by trusting this script's own
    report — that the restore guarantee holds every time. Each iteration
    still launches the real app, so this exercises the actual code path
    in run_once(), not a reimplementation of it.

    The last two modes deliver REAL OS signals (SIGINT/SIGTERM) to this
    process's own pid, exercising the actual installed signal handler
    (see run_once()) rather than a synthetic exception standing in for
    one. Since that handler calls sys.exit(1), run_once() legitimately
    exits via SystemExit for those two modes — expected, and caught right
    here so the self-test harness itself survives to check the result and
    move on to the next mode instead of the whole script dying mid-suite."""
    global _INJECT_FAILURE
    import contextlib
    import io

    # (mode, substring that must appear in output if this mode's failure
    # actually fired, whether run_once() is expected to exit via a
    # propagating BaseException for this mode)
    modes = [
        ("write_temp_config", "injected failure in write_temp_config", False),
        ("protocol_checks", "injected failure in protocol_checks", False),
        ("quit_app", "injected failure in quit_app", False),
        ("sigint_during_quit_wait", "signal SIGINT received", True),
        ("sigterm_mid_run", "signal SIGTERM received", True),
    ]
    overall_ok = True
    for mode, marker, expect_raised in modes:
        print("=" * 70)
        print(f"SELF-TEST: injecting failure in `{mode}`")
        print("=" * 70)

        if already_running():
            print(f"REFUSING self-test iteration `{mode}`: QuikTerm is running.")
            return 2

        pre = {p.name: (p.read_bytes() if p.exists() else None)
               for p in (SESSION_PATH, CONFIG_PATH, TOKEN_PATH)}
        # Re-captured per iteration: the tidy-up below must only ever kill
        # relays this iteration spawned, never the ones a real instance
        # running elsewhere on the machine owns.
        baseline_relays = set(pids_matching("QuikTermRelay"))

        _INJECT_FAILURE = mode
        buf = io.StringIO()
        raised: "BaseException | None" = None
        try:
            with contextlib.redirect_stdout(buf):
                try:
                    run_once(port, app_binary)
                except BaseException as exc:  # noqa: BLE001 - expected for
                    # the two signal-injection modes: our own installed
                    # handler restores, tears down, and re-raises (see
                    # run_once()'s finally). Contained right here so THIS
                    # harness survives to evaluate the result and continue
                    # to the next mode, rather than the SystemExit
                    # propagating all the way out and killing the suite.
                    raised = exc
        finally:
            _INJECT_FAILURE = None
            # Needed for `quit_app` (injection fires before the real
            # signal is ever sent) and for the two signal modes (run_once
            # exits via sys.exit before its own quit_app-driven cleanup
            # of the launched app can be trusted to have finished); a
            # cheap no-op for `write_temp_config`/`protocol_checks`, and
            # guarantees the next loop iteration's `already_running()`
            # check is never a false positive left over from this one.
            force_kill_stray_processes(baseline_relays)
        output = buf.getvalue()
        print(output)
        if raised is not None:
            print(f"(run_once() exited via {raised!r})")

        post = {p.name: (p.read_bytes() if p.exists() else None)
                for p in (SESSION_PATH, CONFIG_PATH, TOKEN_PATH)}

        identical = {name: pre[name] == post[name] for name in pre}
        report_printed = "All files restored and verified byte-for-byte." in output
        marker_seen = marker in output
        raised_as_expected = (raised is not None) == expect_raised

        mode_ok = (all(identical.values()) and report_printed and marker_seen
                  and raised_as_expected)
        overall_ok = overall_ok and mode_ok
        print(f"SELF-TEST[{mode}]: {'PASS' if mode_ok else 'FAIL'} "
              f"(byte-identical={identical}, "
              f"restore_report_printed={report_printed}, "
              f"marker_seen={marker_seen}, "
              f"raised={raised!r}, raised_as_expected={raised_as_expected})")
        print()

    print("=" * 70)
    print(f"SELF-TEST OVERALL: {'PASS' if overall_ok else 'FAIL'}")
    print("=" * 70)
    return 0 if overall_ok else 1


def main() -> int:
    args = parse_args()
    port = args.port
    app_binary = args.app_binary or default_app_binary()

    print_banner(port, app_binary)

    if args.self_test_restore:
        return self_test_restore(port, app_binary)
    return run_once(port, app_binary)


if __name__ == "__main__":
    sys.exit(main())
