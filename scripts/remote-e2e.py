#!/usr/bin/env python3
"""E2E verification for QuikTerm remote access (Task 15).

Hand-rolled RFC 6455 WebSocket client (no `websockets` package installed in
this environment) — mirrors the framing RemoteServerTests already exercises
against WebSocketCodec/WebSocketFrameDecoder in
Sources/QuikTermCore/Remote/WebSocketCodec.swift.
"""
import base64
import hashlib
import json
import os
import socket
import struct
import sys
import time

HOST = "127.0.0.1"
PORT = 47677
TOKEN_PATH = os.path.expanduser("~/.config/quik-term/remote-token")

PASS = []
FAIL = []


def check(name, cond, detail=""):
    if cond:
        PASS.append(name)
        print(f"PASS: {name}")
    else:
        FAIL.append(name)
        print(f"FAIL: {name} {detail}")


class WS:
    def __init__(self, host, port, path="/ws"):
        self.sock = socket.create_connection((host, port), timeout=10)
        self.sock.settimeout(10)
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

    def send_frame(self, opcode, payload: bytes):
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

    def send_text(self, obj):
        self.send_frame(0x1, json.dumps(obj).encode())

    def send_binary(self, data: bytes):
        self.send_frame(0x2, data)

    def _fill(self, n):
        while len(self._buf) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise RuntimeError("connection closed while reading")
            self._buf.extend(chunk)

    def recv_frame(self, timeout=10):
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

    def recv_text(self, timeout=10):
        opcode, payload = self.recv_frame(timeout)
        assert opcode == 0x1, f"expected text frame, got opcode {opcode}: {payload!r}"
        return json.loads(payload.decode())

    def recv_binary_containing(self, marker: bytes, timeout=10, max_frames=50):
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

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


def main():
    # --- Step 1: HTTP GET / -> 200 with client HTML ---
    import urllib.request
    req = urllib.request.Request(f"http://{HOST}:{PORT}/")
    with urllib.request.urlopen(req, timeout=10) as resp:
        code = resp.status
        body = resp.read().decode("utf-8", errors="replace")
    check("1. GET / returns 200", code == 200, f"got {code}")
    check("1. GET / body contains client HTML", "<html" in body.lower() and "quikterm" in body.lower(),
          f"body head: {body[:120]!r}")

    # --- Bootstrap: trigger token-file creation + prove wrong-token rejection (task step 6a) ---
    # RemoteAuth.token() is lazy — the token file does not exist until the
    # first auth attempt (successful or not) calls verify(), which calls
    # token() internally. This first connection's failed auth is itself a
    # valid instance of step 6 (fresh connection, garbage token -> error,
    # no attach possible); a second, independent instance of step 6 is run
    # again below once the real token is known, for a cleaner assertion.
    boot = WS(HOST, PORT)
    boot.send_text({"type": "auth", "token": "bootstrap-wrong-token"})
    msg = boot.recv_text()
    check("6a. bootstrap wrong-token auth rejected (error frame)",
          msg.get("type") == "error", f"got {msg}")
    # Confirm no attach is possible on this unauthenticated connection.
    boot.send_text({"type": "attach", "cols": 80, "rows": 24})
    msg2 = boot.recv_text()
    check("6a. attach on unauthenticated connection rejected",
          msg2.get("type") == "error" and msg2.get("code") == "unauthorized", f"got {msg2}")
    boot.close()

    check("2. token file exists after bootstrap auth attempt", os.path.exists(TOKEN_PATH))
    with open(TOKEN_PATH) as f:
        token = f.read().strip()
    check("2. token is non-empty", len(token) > 0)

    # --- Step 3: real auth + list ---
    ws = WS(HOST, PORT)
    ws.send_text({"type": "auth", "token": token})
    authed_msg = ws.recv_text()
    check("3. auth with real token -> authed", authed_msg.get("type") == "authed", f"got {authed_msg}")
    # RemoteBroker's auth handler pushes an unsolicited `sessions` frame
    # right after `authed` (see RemoteBroker.handleText's .auth case) —
    # consume it before sending our own explicit `list`, or it gets
    # mistaken for the reply to `list` and leaves a stray frame in the
    # queue for the next recv_text() call to trip over.
    auto_sessions_msg = ws.recv_text()
    check("3. auth success auto-pushes a sessions frame",
          auto_sessions_msg.get("type") == "sessions", f"got {auto_sessions_msg}")

    ws.send_text({"type": "list"})
    sessions_msg = ws.recv_text()
    check("3. list -> sessions frame", sessions_msg.get("type") == "sessions", f"got {sessions_msg}")
    tabs = sessions_msg.get("tabs", [])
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
    # RemoteBroker.Connection sends the scrollback-replay binary frame(s)
    # BEFORE the "attached" text ack (see handleAuthed's .attach case:
    # sendBinary(replay) happens, then send(.attached(...))) — skip binary
    # frames until the text ack arrives.
    attached_msg = None
    deadline = time.time() + 10
    while time.time() < deadline:
        opcode, payload = ws.recv_frame(timeout=max(0.1, deadline - time.time()))
        if opcode == 0x1:
            attached_msg = json.loads(payload.decode())
            break
    check("4. attach -> attached", attached_msg is not None and attached_msg.get("type") == "attached",
          f"got {attached_msg}")

    marker = f"remote-e2e-{os.getpid()}-{int(time.time())}"
    cmd = f"echo {marker}\n"
    ws.send_binary(cmd.encode())
    found = ws.recv_binary_containing(marker.encode(), timeout=15)
    check("4. echoed marker returned on binary frame (browser->server->broker->pty->shell->back)",
          found is not None, f"marker={marker!r} not seen; last collected snippet omitted")

    # --- Step 5: create-tab -> new sessions broadcast with one more tab ---
    before_count = len(tabs)
    ws.send_text({"type": "create-tab"})
    # The broadcast may arrive after some trailing binary output frames from
    # the previous command; skip non-"sessions" text frames defensively but
    # binary frames may also interleave, so filter by opcode/type.
    new_tab_count = None
    deadline = time.time() + 10
    while time.time() < deadline:
        opcode, payload = ws.recv_frame(timeout=max(0.1, deadline - time.time()))
        if opcode != 0x1:
            continue
        obj = json.loads(payload.decode())
        if obj.get("type") == "sessions":
            new_tab_count = len(obj.get("tabs", []))
            break
    check("5. create-tab -> sessions frame with one more tab",
          new_tab_count == before_count + 1, f"before={before_count} after={new_tab_count}")

    # --- Step 6b: independent fresh-connection wrong-token rejection ---
    ws2 = WS(HOST, PORT)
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

    print()
    print(f"RESULT: {len(PASS)} passed, {len(FAIL)} failed")
    if FAIL:
        print("FAILED CHECKS:", FAIL)
        sys.exit(1)
    sys.exit(0)


if __name__ == "__main__":
    main()
