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

  1. Refusing to run at all if a QuikTerm instance is already running (it
     would otherwise attach to and tear down the user's live session).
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
SESSION_PATH = Path.home() / "Library/Application Support/QuikTerm/session.json"
CONFIG_PATH = Path.home() / ".config/quik-term/config.toml"
TOKEN_PATH = Path.home() / ".config/quik-term/remote-token"
APP_PROCESS_PATTERN = r"MacOS/QuikTerm$"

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

def already_running() -> bool:
    result = subprocess.run(["pgrep", "-f", APP_PROCESS_PATTERN],
                            capture_output=True, text=True)
    return result.returncode == 0 and result.stdout.strip() != ""


def force_kill_stray_processes() -> None:
    """Self-test-only safety net: the `quit_app` injection mode means
    `run_once()` never actually signals the real process it launched (the
    injected exception fires before `proc.send_signal(...)` runs at all).
    Bypasses `quit_app` entirely and kills by pattern so a self-test run
    never leaves a live QuikTerm/QuikTermRelay process behind between
    iterations — cheap no-op when nothing matches."""
    for pattern in (APP_PROCESS_PATTERN, "QuikTermRelay"):
        result = subprocess.run(["pgrep", "-f", pattern],
                                capture_output=True, text=True)
        if result.returncode != 0:
            continue
        for pid_str in result.stdout.strip().splitlines():
            if not pid_str:
                continue
            try:
                os.kill(int(pid_str), signal.SIGKILL)
            except (ValueError, ProcessLookupError):
                pass
    time.sleep(1)


def find_relay_pids() -> list[str]:
    result = subprocess.run(["pgrep", "-f", "QuikTermRelay"],
                            capture_output=True, text=True)
    if result.returncode != 0:
        return []
    return [p for p in result.stdout.strip().splitlines() if p]


def quit_app(proc: "subprocess.Popen | None", timeout: float = 10.0) -> None:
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
    relay_pids = find_relay_pids()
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
        # Server sends a `hello` text frame immediately on open
        # (RemoteBroker.open -> connection.send(.hello(version: 1))) —
        # consume it here so callers don't have to special-case it.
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
        deadline = time.time() + timeout
        while time.time() < deadline:
            try:
                self.recv_frame(timeout=quiet)
                drained += 1
            except (socket.timeout, OSError):
                return drained
        return drained

    def close(self) -> None:
        try:
            self.sock.close()
        except OSError:
            pass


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


def run_protocol_checks(host: str, port: int) -> None:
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
    boot.send_text({"type": "attach", "cols": 80, "rows": 24})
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

    # --- Step 4: attach + input/output roundtrip (THE core proof) ---
    ws.send_text({"type": "attach", "target": pane_id, "cols": 80, "rows": 24})
    # ORDERING INVARIANT: RemoteBroker.Connection sends the "attached" text
    # ack BEFORE the scrollback-replay binary frame(s) (see handleAuthed's
    # .attach case). The web client resets its terminal on attach and drops
    # binary frames until the ack arrives — frames still in flight from the
    # pane it just left would otherwise land on the new pane's screen — so
    # the ack is its only marker for "everything after this is the new
    # session". With the replay first, the client discards the whole
    # scrollback and shows a blank terminal. Step 4c below pins this order
    # explicitly; recv_message here skips binary frames, and also any
    # unsolicited `sessions` broadcast that happens to race the ack (see
    # note above — this raced in practice on a real run of this script).
    attached_msg = ws.recv_message("attached", timeout=10)
    check("4. attach -> attached", attached_msg is not None, f"got {attached_msg}")

    marker = f"remote-e2e-{os.getpid()}-{int(time.time())}"
    cmd = f"echo {marker}\n"
    ws.send_binary(cmd.encode())
    found = ws.recv_binary_containing(marker.encode(), timeout=15)
    check("4. echoed marker returned on binary frame (browser->server->broker->pty->shell->back)",
          found is not None, f"marker={marker!r} not seen")

    # --- Step 4c: re-attach ordering — `attached` MUST precede replay bytes ---
    # This is the exact invariant app.js depends on: it resets the terminal
    # in attach() and gates binary frames until the ack, so any replay byte
    # arriving before the ack is silently discarded and the pane renders
    # blank. A shell sitting at a prompt emits nothing more, so it stays
    # blank. This also covers reconnect-after-drop, which is how a client
    # dropped for lagging is supposed to recover. Asserted on a RE-attach
    # so the pane is guaranteed to have produced output already (the marker
    # echoed in step 4 is in the ring).
    #
    # Fence first: step 4 stopped reading the moment it saw its marker, so
    # the tail of that command's output (prompt redraw, etc.) is still on the
    # socket. Those frames predate the detach and say nothing about attach
    # ordering — counting them would just re-measure the known, pre-existing
    # trailing-sink-callback residual (PtySession.removeSink is async).
    ws.drain_until_quiet()
    ws.send_text({"type": "detach"})
    ws.send_text({"type": "attach", "target": pane_id, "cols": 80, "rows": 24})
    ack_seen = False
    binary_before_ack = 0
    deadline = time.time() + 10
    try:
        while time.time() < deadline:
            opcode, payload = ws.recv_frame(timeout=max(0.05, deadline - time.time()))
            if opcode == 0x1:
                obj = json.loads(payload.decode())
                if obj.get("type") == "attached":
                    ack_seen = True
                    break
                continue  # unsolicited `sessions` broadcasts may interleave
            if opcode == 0x2:
                binary_before_ack += 1
    except (socket.timeout, OSError):
        pass
    check("4c. re-attach -> attached ack received", ack_seen)
    check("4c. attached ack precedes every replay binary frame "
          "(app.js's attach gate would discard the scrollback otherwise)",
          binary_before_ack == 0,
          f"{binary_before_ack} binary frame(s) arrived before the ack")

    replay = ws.recv_binary_containing(marker.encode(), timeout=10)
    check("4c. replay after the ack is non-empty and carries the pane's scrollback",
          replay is not None and len(replay) > 0,
          f"marker={marker!r} not found in the replay for a pane that has produced output")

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

    # --- Step 6b: independent fresh-connection wrong-token rejection ---
    ws2 = WS(host, port)
    ws2.send_text({"type": "auth", "token": "still-garbage-" + token[:8]})
    err = ws2.recv_text()
    check("6b. fresh connection, garbage token -> error frame",
          err.get("type") == "error", f"got {err}")
    ws2.send_text({"type": "attach", "target": pane_id, "cols": 80, "rows": 24})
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
            out_lines.append(line)
        base = "\n".join(out_lines).rstrip()
    else:
        base = (
            'edge = "top"\n'
            'hotkey = "ctrl+`"\n'
            'screen = "main"'
        )
    text = base + f"\n\n[remote]\nenabled = true\nbind = \"127.0.0.1\"\nport = {port}\n"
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
        print("REFUSING TO RUN: a QuikTerm instance is already running.")
        print("This script quits whatever QuikTerm process it launches, and "
              "reuses the single real session.json/config.toml/remote-token "
              "paths — running it against your live session would attach to "
              "and tear down real work. Quit QuikTerm first, then re-run.")
        return 2

    if not app_binary.exists():
        print(f"REFUSING TO RUN: app binary not found at {app_binary}. "
              f"Run `make app` first, or pass --app-binary.")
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
    try:
        # Both mutations of the user's real files happen HERE, inside the
        # try — not before it. If either raises (disk full, permission
        # error, a malformed existing config tripping the [remote]-
        # stripping loop) or this is interrupted mid-write, the except/
        # finally below still runs and still restores.
        write_temp_session()
        write_temp_config(port, config_existed, original_config_text)

        with open(log_path, "wb") as log_file:
            proc = subprocess.Popen([str(app_binary)], stdout=log_file, stderr=log_file)
        print(f"Launched QuikTerm (pid {proc.pid}), log at {log_path}")

        if not wait_for_http_ready("127.0.0.1", port, timeout=20):
            check("0. app became ready (HTTP 200) within 20s", False,
                  f"see {log_path}")
        else:
            check("0. app became ready (HTTP 200) within 20s", True)
            run_protocol_checks("127.0.0.1", port)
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
            quit_app(proc)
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
            force_kill_stray_processes()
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
