// Unit tests for Resources/remote/protocol.js, run under `node --test`.
// A fake WebSocket (injected via `wsFactory`) drives connect() so these
// run with no browser and no real network.

import { test } from "node:test";
import assert from "node:assert/strict";
import { connect, readToken, PROTOCOL_VERSION } from "../../Resources/remote/protocol.js";

class FakeSocket {
  constructor(url) {
    this.url = url;
    this.readyState = 0; // CONNECTING
    this.sent = [];
    this.closed = false;
    this.onopen = null;
    this.onmessage = null;
    this.onclose = null;
  }
  send(data) {
    this.sent.push(data);
  }
  close() {
    this.closed = true;
  }
  // --- test helpers simulating browser-fired events ---
  triggerOpen() {
    this.readyState = 1; // OPEN
    if (this.onopen) this.onopen();
  }
  triggerMessage(data) {
    if (this.onmessage) this.onmessage({ data });
  }
  triggerClose() {
    this.readyState = 3; // CLOSED
    if (this.onclose) this.onclose();
  }
}

function withFakeTimer(fn) {
  const scheduled = [];
  const original = global.setTimeout;
  global.setTimeout = (cb, ms) => {
    scheduled.push(ms);
    return 0; // never actually fires: keeps `created` pointed at one socket
  };
  try {
    fn(scheduled);
  } finally {
    global.setTimeout = original;
  }
}

test("PROTOCOL_VERSION is 2 (matches the server's hello.version)", () => {
  assert.strictEqual(PROTOCOL_VERSION, 2);
});

test("sends auth with the token as soon as the socket opens", () => {
  let created;
  connect({
    url: "ws://host/ws",
    token: "tok-123",
    wsFactory: (url) => (created = new FakeSocket(url)),
  });
  assert.strictEqual(created.url, "ws://host/ws");
  assert.strictEqual(created.sent.length, 0, "nothing sent before open");
  created.triggerOpen();
  assert.strictEqual(created.sent.length, 1);
  assert.deepStrictEqual(JSON.parse(created.sent[0]), { type: "auth", token: "tok-123" });
});

test("dispatches parsed JSON text frames to onMessage", () => {
  let created;
  const received = [];
  connect({
    url: "ws://host/ws",
    token: "t",
    onMessage: (msg) => received.push(msg),
    wsFactory: (url) => (created = new FakeSocket(url)),
  });
  created.triggerOpen();
  created.triggerMessage(JSON.stringify({ type: "sessions", tabs: [] }));
  created.triggerMessage(JSON.stringify({ type: "attached", target: "%1", streamId: 0 }));
  assert.deepStrictEqual(received, [
    { type: "sessions", tabs: [] },
    { type: "attached", target: "%1", streamId: 0 },
  ]);
});

test("sendBinary(streamId, bytes) prefixes the frame with the one-byte stream id", () => {
  let created;
  const client = connect({
    url: "ws://host/ws",
    token: "t",
    wsFactory: (url) => (created = new FakeSocket(url)),
  });
  created.triggerOpen();
  created.sent = []; // drop the auth frame already recorded
  client.sendBinary(3, new Uint8Array([10, 20, 30]));
  assert.strictEqual(created.sent.length, 1);
  const frame = created.sent[0];
  assert.ok(frame instanceof Uint8Array);
  assert.strictEqual(frame[0], 3);
  assert.deepStrictEqual(Array.from(frame.subarray(1)), [10, 20, 30]);
});

test("sendBinary accepts a string payload (keyboard input) and still prefixes it", () => {
  let created;
  const client = connect({
    url: "ws://host/ws",
    token: "t",
    wsFactory: (url) => (created = new FakeSocket(url)),
  });
  created.triggerOpen();
  created.sent = [];
  client.sendBinary(0, "hi");
  const frame = created.sent[0];
  assert.strictEqual(frame[0], 0);
  assert.deepStrictEqual(Array.from(frame.subarray(1)), Array.from(new TextEncoder().encode("hi")));
});

test("routes binary frames to onBinary with the stream id split off", () => {
  let created;
  const received = [];
  connect({
    url: "ws://host/ws",
    token: "t",
    onBinary: (streamId, bytes) => received.push({ streamId, bytes: Array.from(bytes) }),
    wsFactory: (url) => (created = new FakeSocket(url)),
  });
  created.triggerOpen();
  created.triggerMessage(new Uint8Array([0, 104, 105]).buffer);
  assert.deepStrictEqual(received, [{ streamId: 0, bytes: [104, 105] }]);
});

test("reconnect backoff doubles from 500ms and caps at 10000ms", () => {
  withFakeTimer((scheduled) => {
    let created;
    connect({
      url: "ws://host/ws",
      token: "t",
      wsFactory: (url) => (created = new FakeSocket(url)),
    });
    // Simulate repeated disconnects. The scheduled callback never actually
    // fires (see withFakeTimer), so `created` keeps referring to the same
    // fake socket and each close doubles the delay left over from the last.
    for (let i = 0; i < 7; i++) created.triggerClose();
    assert.deepStrictEqual(scheduled, [500, 1000, 2000, 4000, 8000, 10000, 10000]);
  });
});

test("a successful open resets the backoff delay", () => {
  withFakeTimer((scheduled) => {
    let created;
    connect({
      url: "ws://host/ws",
      token: "t",
      wsFactory: (url) => (created = new FakeSocket(url)),
    });
    created.triggerClose();
    created.triggerClose();
    assert.deepStrictEqual(scheduled, [500, 1000]);
    created.triggerOpen(); // reconnected successfully
    created.triggerClose();
    assert.deepStrictEqual(scheduled, [500, 1000, 500]);
  });
});

test("authFailed (auth error) closes the socket and stops further retries", () => {
  withFakeTimer((scheduled) => {
    let created;
    const statuses = [];
    connect({
      url: "ws://host/ws",
      token: "bad-token",
      onStatus: (s) => statuses.push(s),
      wsFactory: (url) => (created = new FakeSocket(url)),
    });
    created.triggerOpen();
    created.triggerMessage(JSON.stringify({ type: "error", code: "auth", message: "bad token" }));
    assert.ok(created.closed, "socket should be closed after an auth error");
    created.triggerClose();
    assert.deepStrictEqual(scheduled, [], "no reconnect should ever be scheduled after auth failure");
    assert.ok(statuses.some((s) => s.state === "fatal"));
  });
});

test("authFailed via unauthorized error code also stops retries", () => {
  withFakeTimer((scheduled) => {
    let created;
    connect({
      url: "ws://host/ws",
      token: "t",
      wsFactory: (url) => (created = new FakeSocket(url)),
    });
    created.triggerOpen();
    created.triggerMessage(JSON.stringify({ type: "error", code: "unauthorized", message: "nope" }));
    created.triggerClose();
    assert.deepStrictEqual(scheduled, []);
  });
});

test("a non-auth error is forwarded to onMessage and does not stop retries", () => {
  withFakeTimer((scheduled) => {
    let created;
    const received = [];
    connect({
      url: "ws://host/ws",
      token: "t",
      onMessage: (m) => received.push(m),
      wsFactory: (url) => (created = new FakeSocket(url)),
    });
    created.triggerOpen();
    created.triggerMessage(JSON.stringify({ type: "error", code: "fs", message: "nope" }));
    assert.strictEqual(created.closed, false);
    assert.deepStrictEqual(received, [{ type: "error", code: "fs", message: "nope" }]);
    created.triggerClose();
    assert.deepStrictEqual(scheduled, [500]);
  });
});

test("hello with a mismatched version is fatal, not forwarded, and stops retries", () => {
  withFakeTimer((scheduled) => {
    let created;
    const received = [];
    const statuses = [];
    connect({
      url: "ws://host/ws",
      token: "t",
      onMessage: (m) => received.push(m),
      onStatus: (s) => statuses.push(s),
      wsFactory: (url) => (created = new FakeSocket(url)),
    });
    created.triggerOpen();
    created.triggerMessage(JSON.stringify({ type: "hello", version: 1 }));
    assert.deepStrictEqual(received, []);
    assert.ok(created.closed);
    assert.ok(statuses.some((s) => s.state === "fatal" && /v1/.test(s.message)));
    created.triggerClose();
    assert.deepStrictEqual(scheduled, []);
  });
});

test("hello with the matching version is swallowed (not forwarded) and does not close", () => {
  let created;
  const received = [];
  connect({
    url: "ws://host/ws",
    token: "t",
    onMessage: (m) => received.push(m),
    wsFactory: (url) => (created = new FakeSocket(url)),
  });
  created.triggerOpen();
  created.triggerMessage(JSON.stringify({ type: "hello", version: PROTOCOL_VERSION }));
  assert.deepStrictEqual(received, []);
  assert.strictEqual(created.closed, false);
});

test("a matching hello is delivered to onHello, which is how leaderKey reaches the client", () => {
  let created;
  const hellos = [];
  connect({
    url: "ws://host/ws",
    token: "t",
    onHello: (m) => hellos.push(m),
    wsFactory: (url) => (created = new FakeSocket(url)),
  });
  created.triggerOpen();
  created.triggerMessage(JSON.stringify({ type: "hello", version: PROTOCOL_VERSION, leaderKey: "ctrl+a" }));
  assert.deepStrictEqual(hellos, [{ type: "hello", version: PROTOCOL_VERSION, leaderKey: "ctrl+a" }]);
});

test("a mismatched hello is not delivered to onHello", () => {
  withFakeTimer(() => {
    let created;
    const hellos = [];
    connect({
      url: "ws://host/ws",
      token: "t",
      onHello: (m) => hellos.push(m),
      wsFactory: (url) => (created = new FakeSocket(url)),
    });
    created.triggerOpen();
    created.triggerMessage(JSON.stringify({ type: "hello", version: 1 }));
    assert.deepStrictEqual(hellos, []);
  });
});

test("close() is a clean shutdown: no further reconnect is scheduled", () => {
  withFakeTimer((scheduled) => {
    let created;
    const client = connect({
      url: "ws://host/ws",
      token: "t",
      wsFactory: (url) => (created = new FakeSocket(url)),
    });
    created.triggerOpen();
    client.close();
    assert.ok(created.closed);
    created.triggerClose();
    assert.deepStrictEqual(scheduled, []);
  });
});

test("readToken reads the token from location.hash and scrubs it from the URL", () => {
  const stored = new Map();
  const storage = {
    getItem: (k) => (stored.has(k) ? stored.get(k) : null),
    setItem: (k, v) => stored.set(k, v),
  };
  const replaceStateCalls = [];
  const history = { replaceState: (...args) => replaceStateCalls.push(args) };
  const loc = { hash: "#s3cr3t", pathname: "/remote" };

  const token = readToken(loc, storage, history);

  assert.strictEqual(token, "s3cr3t");
  assert.strictEqual(storage.getItem("qt-token"), "s3cr3t");
  assert.deepStrictEqual(replaceStateCalls, [[null, "", "/remote"]]);
});

test("readToken falls back to sessionStorage when the hash is empty (reload case)", () => {
  const stored = new Map([["qt-token", "stored-token"]]);
  const storage = {
    getItem: (k) => (stored.has(k) ? stored.get(k) : null),
    setItem: (k, v) => stored.set(k, v),
  };
  const history = { replaceState: () => {} };
  const loc = { hash: "", pathname: "/remote" };

  const token = readToken(loc, storage, history);
  assert.strictEqual(token, "stored-token");
});

test("readToken returns empty string when neither hash nor storage has a token", () => {
  const storage = { getItem: () => null, setItem: () => {} };
  const history = { replaceState: () => {} };
  const loc = { hash: "", pathname: "/remote" };
  assert.strictEqual(readToken(loc, storage, history), "");
});
