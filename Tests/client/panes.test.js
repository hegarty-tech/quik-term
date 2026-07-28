// Unit tests for Resources/remote/panes.js: one terminal per visible leaf,
// each on its own multiplexed stream. A fake protocol client and a fake
// terminal factory stand in for the socket and xterm.
import { test } from "node:test";
import assert from "node:assert/strict";
import { createPaneManager, createStreamPool, MAX_STREAMS } from "../../Resources/remote/panes.js";
import { makeElement } from "./fakedom.js";

function fakeClient() {
  const sent = [];
  const binary = [];
  return {
    sent, binary,
    send: (msg) => sent.push(msg),
    sendBinary: (streamId, bytes) => binary.push([streamId, bytes]),
    types: () => sent.map((m) => m.type),
    ofType: (type) => sent.filter((m) => m.type === type),
    clear: () => { sent.length = 0; binary.length = 0; },
  };
}

function fakeTerminals() {
  const made = [];
  const factory = ({ paneId, element, cols, rows }) => {
    const term = {
      paneId, element, cols, rows,
      written: [], resets: 0, focuses: 0, disposed: false,
      dataHandler: null, resizeHandler: null,
      write: (bytes) => term.written.push(bytes),
      reset: () => { term.resets += 1; },
      focus: () => { term.focuses += 1; },
      dispose: () => { term.disposed = true; },
      onData: (cb) => { term.dataHandler = cb; },
      onResize: (cb) => { term.resizeHandler = cb; },
      /** Simulates the user typing into this terminal. */
      type: (text) => term.dataHandler(text),
    };
    made.push(term);
    return term;
  };
  factory.made = made;
  factory.byPane = (paneId) => made.filter((t) => t.paneId === paneId).at(-1);
  return factory;
}

/** A split tab: two panes side by side. */
function tabA() {
  return [
    { paneId: "%1", element: makeElement("div"), cols: 80, rows: 24 },
    { paneId: "%2", element: makeElement("div"), cols: 40, rows: 24 },
  ];
}
function tabB() {
  return [{ paneId: "%9", element: makeElement("div"), cols: 120, rows: 30 }];
}

function setup() {
  const client = fakeClient();
  const createTerminal = fakeTerminals();
  const manager = createPaneManager({ client, createTerminal });
  return { client, createTerminal, manager };
}

// --- stream id allocation ------------------------------------------------

test("the stream pool hands out 0..15 and refuses a 17th", () => {
  const pool = createStreamPool();
  assert.strictEqual(MAX_STREAMS, 16);
  const ids = [];
  for (let i = 0; i < MAX_STREAMS; i += 1) ids.push(pool.alloc());
  assert.deepStrictEqual(ids, [...Array(16).keys()]);
  assert.strictEqual(pool.alloc(), null);
});

test("the stream pool reuses a freed id", () => {
  const pool = createStreamPool();
  for (let i = 0; i < MAX_STREAMS; i += 1) pool.alloc();
  pool.free(7);
  assert.strictEqual(pool.alloc(), 7);
  assert.strictEqual(pool.alloc(), null);
});

// --- attach --------------------------------------------------------------

test("showing a two-pane tab allocates two distinct ids and attaches both", () => {
  const { client, manager } = setup();
  manager.show(tabA());

  const attaches = client.ofType("attach");
  assert.strictEqual(attaches.length, 2);
  assert.deepStrictEqual(attaches.map((m) => m.target), ["%1", "%2"]);
  const ids = attaches.map((m) => m.streamId);
  assert.strictEqual(new Set(ids).size, 2, `stream ids must be distinct, got ${ids}`);
  for (const id of ids) assert.ok(Number.isInteger(id) && id >= 0 && id < MAX_STREAMS);
});

test("each attach carries that pane's own cols and rows", () => {
  const { client, manager } = setup();
  manager.show(tabA());
  assert.deepStrictEqual(
    client.ofType("attach").map((m) => [m.target, m.cols, m.rows]),
    [["%1", 80, 24], ["%2", 40, 24]]
  );
});

test("the attach uses the size the terminal actually fitted to", () => {
  const client = fakeClient();
  // A real xterm fits itself to its box on open, so its own cols/rows are
  // authoritative; the spec's are only the caller's estimate from the box.
  const manager = createPaneManager({
    client,
    createTerminal: ({ paneId }) => ({
      cols: 97, rows: 41, write() {}, reset() {}, focus() {}, dispose() {},
      onData() {}, onResize() {}, paneId,
    }),
  });
  manager.show([{ paneId: "%1", element: makeElement("div"), cols: 80, rows: 24 }]);
  assert.deepStrictEqual(client.ofType("attach").map((m) => [m.cols, m.rows]), [[97, 41]]);
  assert.deepStrictEqual(manager.panes().map((p) => [p.cols, p.rows]), [[97, 41]]);
});

test("one terminal is created per visible leaf, in its own element", () => {
  const { createTerminal, manager } = setup();
  const specs = tabA();
  manager.show(specs);
  assert.strictEqual(createTerminal.made.length, 2);
  assert.strictEqual(createTerminal.made[0].element, specs[0].element);
  assert.strictEqual(createTerminal.made[1].element, specs[1].element);
});

// --- tab switching -------------------------------------------------------

test("switching tabs detaches every old stream before attaching the new set", () => {
  const { client, manager } = setup();
  manager.show(tabA());
  const oldIds = client.ofType("attach").map((m) => m.streamId);
  client.clear();

  manager.show(tabB());
  assert.deepStrictEqual(client.types(), ["detach", "detach", "attach"],
    "both detaches must precede the attach");
  assert.deepStrictEqual(client.ofType("detach").map((m) => m.streamId).sort(), [...oldIds].sort());
  assert.deepStrictEqual(client.ofType("attach").map((m) => m.target), ["%9"]);
});

test("switching tabs disposes the old terminals", () => {
  const { createTerminal, manager } = setup();
  manager.show(tabA());
  manager.show(tabB());
  assert.deepStrictEqual(createTerminal.made.map((t) => t.disposed), [true, true, false]);
});

test("stream ids freed by a tab switch are reused by the next tab", () => {
  const { client, manager } = setup();
  manager.show(tabA());
  const first = client.ofType("attach").map((m) => m.streamId);
  client.clear();
  manager.show(tabB());
  assert.deepStrictEqual(client.ofType("attach").map((m) => m.streamId), [first[0]]);
});

test("a pane still present across a re-render keeps its stream and terminal", () => {
  const { client, createTerminal, manager } = setup();
  const specs = tabA();
  manager.show(specs);
  const ids = client.ofType("attach").map((m) => m.streamId);
  client.clear();

  manager.show([specs[0], { paneId: "%2", element: specs[1].element, cols: 60, rows: 24 }]);
  assert.deepStrictEqual(client.ofType("attach"), []);
  assert.deepStrictEqual(client.ofType("detach"), []);
  assert.strictEqual(createTerminal.made.length, 2, "no terminal churn on re-render");
  assert.deepStrictEqual(client.ofType("resize"), [{ type: "resize", streamId: ids[1], cols: 60, rows: 24 }]);
});

test("a pane remounted into a fresh element is rebuilt, not left orphaned", () => {
  const { client, createTerminal, manager } = setup();
  const specs = tabA();
  manager.show(specs);
  const idA = client.ofType("attach")[0].streamId;
  client.clear();

  // What a structural re-render does: layout.js builds new elements, so the
  // old terminal's DOM is no longer on screen and must be rebuilt.
  const moved = { paneId: "%1", element: makeElement("div"), cols: 80, rows: 24 };
  manager.show([moved, specs[1]]);

  assert.strictEqual(createTerminal.byPane("%1").element, moved.element);
  assert.strictEqual(createTerminal.made.filter((t) => t.paneId === "%1").length, 2);
  assert.strictEqual(createTerminal.made[0].disposed, true);
  assert.deepStrictEqual(client.types(), ["detach", "attach"]);
  assert.strictEqual(client.ofType("attach")[0].streamId, idA, "the freed id comes straight back");
});

// --- the attach gate -----------------------------------------------------

test("output is discarded until the attached ack, then written (ack precedes replay)", () => {
  const { client, createTerminal, manager } = setup();
  manager.show(tabA());
  const streamId = client.ofType("attach")[0].streamId;
  const term = createTerminal.byPane("%1");

  manager.handleBinary(streamId, "stale from the pane we left");
  assert.deepStrictEqual(term.written, [], "bytes before the ack belong to the previous stream");

  // The server sends `attached` BEFORE replaying the ring — opening the
  // gate on the ack is what makes the scrollback render at all.
  manager.handleMessage({ type: "attached", target: "%1", streamId });
  manager.handleBinary(streamId, "replayed scrollback");
  manager.handleBinary(streamId, "live output");
  assert.deepStrictEqual(term.written, ["replayed scrollback", "live output"]);
});

test("a reused stream id does not leak the previous pane's in-flight bytes", () => {
  const { client, createTerminal, manager } = setup();
  manager.show(tabA());
  const oldId = client.ofType("attach")[0].streamId;
  manager.handleMessage({ type: "attached", target: "%1", streamId: oldId });
  client.clear();

  manager.show(tabB());
  const newId = client.ofType("attach")[0].streamId;
  assert.strictEqual(newId, oldId, "precondition: the id was reused");
  manager.handleBinary(newId, "trailing bytes from %1");
  assert.deepStrictEqual(createTerminal.byPane("%9").written, []);
});

test("binary for an unknown stream id is ignored", () => {
  const { manager } = setup();
  manager.show(tabA());
  manager.handleBinary(15, "nobody's");
  manager.handleBinary(200, "nobody's");
});

test("a connection-ending error clears the gates so a last word is not suppressed", () => {
  for (const code of ["protocol", "lagging"]) {
    const { client, createTerminal, manager } = setup();
    manager.show(tabA());
    manager.handleMessage({ type: "error", code, message: "nope" });
    const streamId = client.ofType("attach")[0].streamId;
    manager.handleBinary(streamId, "after the error");
    assert.deepStrictEqual(createTerminal.byPane("%1").written, ["after the error"],
      `error{code:"${code}"} ends the connection, so nothing is left to order against`);
  }
});

// The regression this guards: an `error` carries no `streamId`, so ungating
// every pane on any error meant one pane's failed attach opened the gate of a
// pane still waiting for its own `attached` — and the bytes still in flight
// from that stream's previous occupant landed in the fresh terminal.
test("a not_found from one pane's failed attach does not ungate its neighbour", () => {
  const { client, createTerminal, manager } = setup();
  // A tab whose panes were showing before: %9 held the id %2 is about to get.
  manager.show(tabB());
  const recycled = client.ofType("attach")[0].streamId;
  manager.handleMessage({ type: "attached", target: "%9", streamId: recycled });
  client.clear();

  // Switch to a two-pane tab. %1's pane vanished between the `sessions` push
  // and this attach, so the server answers error{not_found} with no streamId
  // and creates no stream; %2's attach is still in flight.
  manager.show(tabA());
  const attaches = client.ofType("attach");
  const paneTwoStream = attaches.find((m) => m.target === "%2").streamId;
  assert.strictEqual(attaches.find((m) => m.target === "%1").streamId, recycled,
    "precondition: the failing pane took the freed id");
  manager.handleMessage({ type: "error", code: "not_found", message: "no pane" });

  manager.handleBinary(paneTwoStream, "trailing bytes from the old tab");
  assert.deepStrictEqual(createTerminal.byPane("%2").written, [],
    "%2 must stay gated until its own `attached` ack");

  // Its own ack still opens it, as always.
  manager.handleMessage({ type: "attached", target: "%2", streamId: paneTwoStream });
  manager.handleBinary(paneTwoStream, "%2's own replay");
  assert.deepStrictEqual(createTerminal.byPane("%2").written, ["%2's own replay"]);
});

test("an fs error leaves every gate exactly as it was", () => {
  const { client, createTerminal, manager } = setup();
  manager.show(tabA());
  const streamId = client.ofType("attach")[0].streamId;
  manager.handleMessage({ type: "error", code: "fs", message: "no such directory" });
  manager.handleBinary(streamId, "not mine");
  assert.deepStrictEqual(createTerminal.byPane("%1").written, [],
    "the file browser failing a listing must not open a terminal's gate");
});

// --- exited --------------------------------------------------------------

test("exited drops the stream WITHOUT sending detach", () => {
  const { client, manager } = setup();
  manager.show(tabA());
  const streamId = client.ofType("attach")[1].streamId;
  client.clear();

  manager.handleMessage({ type: "exited", streamId });
  assert.deepStrictEqual(client.ofType("detach"), [],
    "the server treats a detach for an exited stream as a protocol error and drops the client");
  assert.deepStrictEqual(client.sent, []);
});

test("exited marks the pane dead, notes it on screen, and frees its id", () => {
  const { client, createTerminal, manager } = setup();
  const specs = tabA();
  manager.show(specs);
  const streamId = client.ofType("attach")[1].streamId;
  manager.handleMessage({ type: "exited", streamId });

  const pane = manager.panes().find((p) => p.paneId === "%2");
  assert.strictEqual(pane.dead, true);
  assert.strictEqual(pane.streamId, null);
  assert.ok(createTerminal.byPane("%2").written.join("").includes("session ended"));

  // Freed: the next attach may take the id back.
  client.clear();
  manager.show([...specs, { paneId: "%3", element: makeElement("div"), cols: 10, rows: 5 }]);
  assert.deepStrictEqual(client.ofType("attach").map((m) => m.streamId), [streamId]);
});

test("a dead pane is dropped on the next render without a detach", () => {
  const { client, manager } = setup();
  const specs = tabA();
  manager.show(specs);
  const streamId = client.ofType("attach")[1].streamId;
  manager.handleMessage({ type: "exited", streamId });
  client.clear();

  manager.show([specs[0]]);
  assert.deepStrictEqual(client.ofType("detach"), []);
  assert.deepStrictEqual(manager.panes().map((p) => p.paneId), ["%1"]);
});

test("a dead pane never sends input", () => {
  const { client, createTerminal, manager } = setup();
  manager.show(tabA());
  const streamId = client.ofType("attach")[0].streamId;
  manager.handleMessage({ type: "exited", streamId });
  createTerminal.byPane("%1").type("ls\r");
  assert.deepStrictEqual(client.binary, []);
});

// --- focus and input -----------------------------------------------------

test("the first pane shown takes focus", () => {
  const { manager } = setup();
  manager.show(tabA());
  assert.strictEqual(manager.focusedPaneId(), "%1");
});

test("input goes out on the focused pane's stream and no other", () => {
  const { client, createTerminal, manager } = setup();
  manager.show(tabA());
  const [idA, idB] = client.ofType("attach").map((m) => m.streamId);

  manager.sendInput("from the accessory row");
  assert.deepStrictEqual(client.binary, [[idA, "from the accessory row"]]);

  manager.focus("%2");
  manager.sendInput("now the other one");
  assert.deepStrictEqual(client.binary.at(-1), [idB, "now the other one"]);
  assert.strictEqual(client.binary.filter(([id]) => id === idA).length, 1,
    "the unfocused pane must not receive input");
});

test("focusing a pane focuses its terminal", () => {
  const { createTerminal, manager } = setup();
  manager.show(tabA());
  manager.focus("%2");
  assert.strictEqual(createTerminal.byPane("%2").focuses, 1);
  manager.focus("%404"); // unknown: ignored, focus unchanged
  assert.strictEqual(manager.focusedPaneId(), "%2");
});

test("typing into a pane sends on that pane's stream and adopts focus", () => {
  const { client, createTerminal, manager } = setup();
  manager.show(tabA());
  const [, idB] = client.ofType("attach").map((m) => m.streamId);

  // A keystroke reaching %2's terminal means the browser already considers
  // %2 focused, so the model follows rather than dropping the byte.
  createTerminal.byPane("%2").type("x");
  assert.deepStrictEqual(client.binary, [[idB, "x"]]);
  assert.strictEqual(manager.focusedPaneId(), "%2");
});

test("focus falls back to a surviving pane when the focused one goes away", () => {
  const { manager } = setup();
  manager.show(tabA());
  manager.focus("%2");
  manager.show([tabA()[0]]);
  assert.strictEqual(manager.focusedPaneId(), "%1");
  manager.show([]);
  assert.strictEqual(manager.focusedPaneId(), null);
});

test("a terminal resize is reported on that pane's stream", () => {
  const { client, createTerminal, manager } = setup();
  manager.show(tabA());
  const [, idB] = client.ofType("attach").map((m) => m.streamId);
  client.clear();
  createTerminal.byPane("%2").resizeHandler({ cols: 55, rows: 12 });
  assert.deepStrictEqual(client.sent, [{ type: "resize", streamId: idB, cols: 55, rows: 12 }]);
});

// --- reconnect -----------------------------------------------------------

test("reattach re-attaches every visible pane with its cols and rows", () => {
  const { client, manager } = setup();
  manager.show(tabA());
  const ids = client.ofType("attach").map((m) => m.streamId);
  for (const streamId of ids) manager.handleMessage({ type: "attached", target: "x", streamId });
  client.clear();

  manager.reattach();
  assert.deepStrictEqual(
    client.ofType("attach").map((m) => [m.target, m.streamId, m.cols, m.rows]),
    [["%1", ids[0], 80, 24], ["%2", ids[1], 40, 24]]
  );
  assert.deepStrictEqual(client.ofType("detach"), [],
    "the old socket is gone; detaching on it is meaningless");
});

test("reattach re-arms the gates and resets the terminals for the replay", () => {
  const { client, createTerminal, manager } = setup();
  manager.show(tabA());
  const streamId = client.ofType("attach")[0].streamId;
  manager.handleMessage({ type: "attached", target: "%1", streamId });
  manager.handleBinary(streamId, "before");

  manager.reattach();
  const term = createTerminal.byPane("%1");
  assert.strictEqual(term.resets, 1);
  manager.handleBinary(streamId, "stale");
  assert.deepStrictEqual(term.written, ["before"], "the gate must close again on reattach");

  manager.handleMessage({ type: "attached", target: "%1", streamId });
  manager.handleBinary(streamId, "replay");
  assert.deepStrictEqual(term.written, ["before", "replay"]);
});

test("reattach skips panes whose session already exited", () => {
  const { client, manager } = setup();
  manager.show(tabA());
  const [idA] = client.ofType("attach").map((m) => m.streamId);
  manager.handleMessage({ type: "exited", streamId: idA });
  client.clear();

  manager.reattach();
  assert.deepStrictEqual(client.ofType("attach").map((m) => m.target), ["%2"]);
});

// --- capacity ------------------------------------------------------------

test("panes beyond the stream capacity are skipped rather than mis-addressed", () => {
  const { client, manager } = setup();
  const specs = [];
  for (let i = 0; i < MAX_STREAMS + 3; i += 1) {
    specs.push({ paneId: `%${i}`, element: makeElement("div"), cols: 80, rows: 24 });
  }
  manager.show(specs);
  assert.strictEqual(client.ofType("attach").length, MAX_STREAMS);
  assert.strictEqual(manager.panes().length, MAX_STREAMS);
});
