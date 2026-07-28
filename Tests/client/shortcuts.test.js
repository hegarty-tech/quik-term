// Unit tests for Resources/remote/shortcuts.js — the tmux-style leader key.
//
// The rule these pin, and the whole reason the old ctrl+shift+… scheme was
// thrown away: *only the leader is ever intercepted*. Every other keystroke
// reaches the terminal, including the key after a leader when it isn't
// bound, and including the leader itself when pressed twice (which sends a
// literal leader through, as tmux does).
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  SHORTCUTS, DEFAULT_LEADER, LEADER_TIMEOUT_MS,
  parseLeader, leaderLabel, leaderBytes, webLabel, matchBinding, createShortcuts,
} from "../../Resources/remote/shortcuts.js";

/** A synthetic KeyboardEvent-like object that records what was done to it. */
function ev(over = {}) {
  return {
    code: "", key: "", ctrlKey: false, shiftKey: false, altKey: false, metaKey: false,
    repeat: false, prevented: 0, stopped: 0,
    preventDefault() { this.prevented += 1; },
    stopPropagation() { this.stopped += 1; },
    ...over,
  };
}

/** ctrl+b, the default leader. */
function leader(over = {}) {
  return ev({ code: "KeyB", key: "b", ctrlKey: true, ...over });
}

/** A plain (unmodified) character keystroke. */
function plain(key, over = {}) {
  return ev({ key, code: `Key${key.toUpperCase()}`, ...over });
}

// --- the binding table -----------------------------------------------------

test("SHORTCUTS is the leader binding table, in the order the design lists", () => {
  assert.deepStrictEqual(SHORTCUTS.map((s) => s.action), [
    "new-tab", "close", "tab", "next-tab", "prev-tab",
    "next-pane", "prev-pane", "split-right", "split-down", "palette", "files", "help",
  ]);
  assert.deepStrictEqual(SHORTCUTS.map((s) => s.display), [
    "t", "x", "1..9", "}", "{", "]", "[", "d", "D", "p", "f", "?",
  ]);
  for (const row of SHORTCUTS) {
    assert.ok(Array.isArray(row.keys) && row.keys.length > 0, `${row.action} needs keys`);
    assert.strictEqual(typeof row.label, "string");
    assert.strictEqual(typeof row.desktop, "string");
  }
});

test("no binding is a bare ctrl+shift chord any more — the table is single keys", () => {
  for (const row of SHORTCUTS) {
    for (const key of row.keys) {
      assert.strictEqual(key.length, 1, `${row.action} key ${JSON.stringify(key)} is not one character`);
    }
  }
});

test("webLabel reads 'leader then <key>' for every row", () => {
  assert.strictEqual(webLabel(SHORTCUTS[0]), "leader then t");
  assert.strictEqual(webLabel(SHORTCUTS.find((s) => s.action === "tab")), "leader then 1..9");
  for (const row of SHORTCUTS) assert.match(webLabel(row), /^leader then /);
});

// --- leader parsing --------------------------------------------------------

test("the default leader is ctrl+b, matching tmux and the server default", () => {
  assert.strictEqual(DEFAULT_LEADER, "ctrl+b");
  assert.deepStrictEqual(parseLeader("ctrl+b"), {
    ctrl: true, shift: false, alt: false, meta: false,
    code: "KeyB", key: "b", label: "ctrl+b",
  });
});

test("parseLeader accepts aliases, spacing and case, and normalizes the label", () => {
  assert.strictEqual(parseLeader("Ctrl + A").label, "ctrl+a");
  assert.strictEqual(parseLeader("Ctrl + A").code, "KeyA");
  assert.strictEqual(parseLeader("control+a").label, "ctrl+a");
  assert.strictEqual(parseLeader("ctrl+shift+z").label, "ctrl+shift+z");
  assert.strictEqual(parseLeader("ctrl+space").code, "Space");
  assert.strictEqual(parseLeader("ctrl+]").code, "BracketRight");
  assert.strictEqual(parseLeader("ctrl+1").code, "Digit1");
});

test("an unusable leader spec parses to null so the caller can fall back", () => {
  for (const spec of [null, undefined, "", "   ", "ctrl+", "ctrl+notakey", 42]) {
    assert.strictEqual(parseLeader(spec), null, JSON.stringify(spec));
  }
});

test("leaderLabel falls back to the default when the spec is unusable", () => {
  assert.strictEqual(leaderLabel("ctrl+a"), "ctrl+a");
  assert.strictEqual(leaderLabel(undefined), "ctrl+b");
  assert.strictEqual(leaderLabel("ctrl+nonsense"), "ctrl+b");
});

test("leaderBytes is the control byte the shell would have seen", () => {
  assert.strictEqual(leaderBytes("ctrl+b"), "\x02");
  assert.strictEqual(leaderBytes("ctrl+a"), "\x01");
  assert.strictEqual(leaderBytes("ctrl+["), "\x1b");
  assert.strictEqual(leaderBytes("ctrl+space"), "\x00");
  assert.strictEqual(leaderBytes(undefined), "\x02", "falls back to the default leader");
});

// --- matchBinding ----------------------------------------------------------

test("matchBinding maps a follow key to its action", () => {
  const cases = [
    ["t", "new-tab"], ["x", "close"], ["}", "next-tab"], ["{", "prev-tab"],
    ["]", "next-pane"], ["[", "prev-pane"], ["p", "palette"], ["f", "files"], ["?", "help"],
  ];
  for (const [key, action] of cases) {
    assert.strictEqual(matchBinding(ev({ key })), action, `${key} -> ${action}`);
  }
});

test("the tmux-era keys still work as unadvertised aliases", () => {
  for (const [key, action] of [["c", "new-tab"], ["n", "next-tab"], [",", "palette"], ["o", "next-pane"]]) {
    assert.strictEqual(matchBinding(ev({ key })), action, `alias ${key} -> ${action}`);
  }
  // …but `p` was reclaimed by the palette, so it must no longer step back a tab.
  assert.notStrictEqual(matchBinding(ev({ key: "p" })), "prev-tab");
  // Aliases stay out of help: one key per action is displayed.
  const displays = SHORTCUTS.map((s) => s.display);
  for (const alias of ["c", "n", ",", "o"]) assert.ok(!displays.includes(alias), `${alias} shown`);
});

test("brackets move between panes; the shifted pair moves between tabs", () => {
  // The frequent hop is pane-to-pane, so it gets the unshifted keys — and it
  // matches the cmd+[ / cmd+] most terminals already use for panes.
  assert.strictEqual(matchBinding(ev({ key: "[" })), "prev-pane");
  assert.strictEqual(matchBinding(ev({ key: "]" })), "next-pane");
  assert.strictEqual(matchBinding(ev({ key: "{" })), "prev-tab");
  assert.strictEqual(matchBinding(ev({ key: "}" })), "next-tab");
});

test("split keys are case-significant: d splits right, shift+d splits down", () => {
  assert.strictEqual(matchBinding(ev({ key: "d" })), "split-right");
  assert.strictEqual(matchBinding(ev({ key: "D", shiftKey: true })), "split-down");
  // The lowercase pass must not swallow `D` into split-right.
  assert.notStrictEqual(matchBinding(ev({ key: "D", shiftKey: true })), "split-right");
});

test("digits 1..9 expand to tab-1..tab-9; 0 is unbound", () => {
  for (let n = 1; n <= 9; n += 1) {
    assert.strictEqual(matchBinding(ev({ key: String(n) })), `tab-${n}`);
  }
  assert.strictEqual(matchBinding(ev({ key: "0" })), null);
});

test("a follow key carrying ctrl/alt/meta is not a binding — it belongs to the shell", () => {
  assert.strictEqual(matchBinding(ev({ key: "c", ctrlKey: true })), null);
  assert.strictEqual(matchBinding(ev({ key: "c", altKey: true })), null);
  assert.strictEqual(matchBinding(ev({ key: "c", metaKey: true })), null);
  // Shift is allowed: "?" is shift+/ on a US layout.
  assert.strictEqual(matchBinding(ev({ key: "?", shiftKey: true })), "help");
});

// --- interception ----------------------------------------------------------

test("with nothing pending, no keystroke at all is intercepted", () => {
  const sc = createShortcuts();
  const ran = [];
  const handlers = new Proxy({}, { get: (_, name) => () => ran.push(name) });
  const cases = [
    plain("a"), plain("c"), plain("f"), ev({ key: ",", code: "Comma" }),
    ev({ key: "1", code: "Digit1" }), ev({ key: "c", ctrlKey: true, code: "KeyC" }),
    ev({ key: "T", code: "KeyT", ctrlKey: true, shiftKey: true }),  // the old chord
    ev({ key: "Tab", code: "Tab", ctrlKey: true, shiftKey: true }), // ditto
  ];
  for (const event of cases) {
    assert.strictEqual(sc.handle(event, handlers), false, JSON.stringify(event.key));
    assert.strictEqual(event.prevented, 0, `preventDefault on ${event.key}`);
    assert.strictEqual(event.stopped, 0, `stopPropagation on ${event.key}`);
  }
  assert.deepStrictEqual(ran, []);
});

test("the leader is consumed and arms the pending state, running nothing", () => {
  const sc = createShortcuts();
  const ran = [];
  const event = leader();
  assert.strictEqual(sc.handle(event, new Proxy({}, { get: (_, n) => () => ran.push(n) })), true);
  assert.strictEqual(event.prevented, 1);
  assert.strictEqual(event.stopped, 1);
  assert.strictEqual(sc.pending(), true);
  assert.deepStrictEqual(ran, []);
});

test("leader then , opens the palette, consumes the key and disarms", () => {
  const sc = createShortcuts();
  let opened = 0;
  sc.handle(leader(), {});
  const event = ev({ key: ",", code: "Comma" });
  assert.strictEqual(sc.handle(event, { palette: () => { opened += 1; } }), true);
  assert.strictEqual(opened, 1);
  assert.strictEqual(event.prevented, 1);
  assert.strictEqual(event.stopped, 1);
  assert.strictEqual(sc.pending(), false);
});

test("every binding fires through the leader", () => {
  const cases = [
    ["t", "new-tab"], ["x", "close"], ["}", "next-tab"], ["{", "prev-tab"],
    ["]", "next-pane"], ["[", "prev-pane"], ["p", "palette"], ["f", "files"], ["?", "help"],
    ["d", "split-right"], ["D", "split-down"],
    ["1", "tab-1"], ["9", "tab-9"],
  ];
  for (const [key, action] of cases) {
    const sc = createShortcuts();
    const ran = [];
    sc.handle(leader(), {});
    sc.handle(ev({ key }), { [action]: () => ran.push(action) });
    assert.deepStrictEqual(ran, [action], `leader ${key}`);
  }
});

test("the leader twice sends one literal leader to the shell and disarms", () => {
  const sc = createShortcuts();
  const sent = [];
  sc.handle(leader(), {});
  const second = leader();
  assert.strictEqual(sc.handle(second, { literal: (data) => sent.push(data) }), true);
  assert.deepStrictEqual(sent, ["\x02"]);
  assert.strictEqual(second.prevented, 1, "the browser must not also see ctrl+b");
  assert.strictEqual(sc.pending(), false, "the pair is complete; a third press re-arms");

  sc.handle(leader(), { literal: (d) => sent.push(d) });
  assert.strictEqual(sc.pending(), true);
  assert.deepStrictEqual(sent, ["\x02"], "the third press arms, it does not send");
});

test("an unmatched key after the leader passes through AND clears the pending state", () => {
  const sc = createShortcuts();
  const ran = [];
  const handlers = new Proxy({}, { get: (_, n) => () => ran.push(n) });
  sc.handle(leader(), {});
  const stray = plain("q");
  assert.strictEqual(sc.handle(stray, handlers), false, "q is not bound: the shell gets it");
  assert.strictEqual(stray.prevented, 0);
  assert.strictEqual(stray.stopped, 0);
  assert.strictEqual(sc.pending(), false, "pending must not survive an unmatched key");
  assert.deepStrictEqual(ran, []);

  // …and because it was cleared, the very next key is a plain keystroke.
  const comma = ev({ key: ",", code: "Comma" });
  assert.strictEqual(sc.handle(comma, handlers), false);
  assert.strictEqual(comma.prevented, 0);
  assert.deepStrictEqual(ran, []);
});

test("a follow key with its own ctrl modifier goes to the shell and disarms", () => {
  const sc = createShortcuts();
  const ran = [];
  sc.handle(leader(), {});
  const ctrlC = ev({ key: "c", code: "KeyC", ctrlKey: true });
  assert.strictEqual(sc.handle(ctrlC, { "new-tab": () => ran.push("new-tab") }), false);
  assert.strictEqual(ctrlC.prevented, 0);
  assert.strictEqual(sc.pending(), false);
  assert.deepStrictEqual(ran, []);
});

test("pending times out, so a stray leader cannot swallow a later keystroke", () => {
  let clock = 1000;
  const sc = createShortcuts({ now: () => clock });
  assert.strictEqual(LEADER_TIMEOUT_MS, 2000);

  sc.handle(leader(), {});
  clock += LEADER_TIMEOUT_MS + 1;
  assert.strictEqual(sc.pending(), false, "pending() reports the timeout too");
  const ran = [];
  const comma = ev({ key: ",", code: "Comma" });
  assert.strictEqual(sc.handle(comma, { palette: () => ran.push("palette") }), false);
  assert.strictEqual(comma.prevented, 0);
  assert.deepStrictEqual(ran, []);
});

test("a key inside the timeout window still matches", () => {
  let clock = 1000;
  const sc = createShortcuts({ now: () => clock });
  sc.handle(leader(), {});
  clock += LEADER_TIMEOUT_MS - 1;
  const ran = [];
  assert.strictEqual(sc.handle(ev({ key: "," }), { palette: () => ran.push("palette") }), true);
  assert.deepStrictEqual(ran, ["palette"]);
});

test("the timeout window is configurable", () => {
  let clock = 0;
  const sc = createShortcuts({ now: () => clock, timeoutMs: 50 });
  sc.handle(leader(), {});
  clock += 51;
  assert.strictEqual(sc.pending(), false);
});

test("clearPending disarms — this is what a window blur wires to", () => {
  const sc = createShortcuts();
  sc.handle(leader(), {});
  assert.strictEqual(sc.pending(), true);
  sc.clearPending();
  assert.strictEqual(sc.pending(), false);
  const ran = [];
  assert.strictEqual(sc.handle(ev({ key: "," }), { palette: () => ran.push("p") }), false);
  assert.deepStrictEqual(ran, []);
});

test("modifier-only keydowns are ignored entirely and never disturb pending", () => {
  const sc = createShortcuts();
  sc.handle(leader(), {});
  // Pressing ctrl+b a second time fires a `Control` keydown FIRST. If that
  // consumed the pending state, the literal-leader pair could never complete.
  for (const mod of [
    ev({ key: "Control", code: "ControlLeft", ctrlKey: true }),
    ev({ key: "Shift", code: "ShiftLeft", shiftKey: true }),
    ev({ key: "Alt", code: "AltLeft", altKey: true }),
    ev({ key: "Meta", code: "MetaRight", metaKey: true }),
  ]) {
    assert.strictEqual(sc.handle(mod, {}), false);
    assert.strictEqual(mod.prevented, 0);
    assert.strictEqual(sc.pending(), true, `${mod.key} cleared the pending state`);
  }
  const sent = [];
  sc.handle(leader(), { literal: (d) => sent.push(d) });
  assert.deepStrictEqual(sent, ["\x02"]);
});

test("auto-repeat on a held leader neither re-arms nor sends a literal", () => {
  const sc = createShortcuts();
  const sent = [];
  sc.handle(leader(), {});
  const held = leader({ repeat: true });
  assert.strictEqual(sc.handle(held, { literal: (d) => sent.push(d) }), true);
  assert.strictEqual(held.prevented, 1, "still swallowed, just inert");
  assert.deepStrictEqual(sent, []);
  assert.strictEqual(sc.pending(), true);
});

test("setLeader re-points the leader; the old one stops being intercepted", () => {
  const sc = createShortcuts();
  sc.setLeader("ctrl+a");
  assert.strictEqual(sc.leaderLabel(), "ctrl+a");
  assert.strictEqual(sc.leaderBytes(), "\x01");

  const oldLeader = leader();
  assert.strictEqual(sc.handle(oldLeader, {}), false, "ctrl+b is now the shell's");
  assert.strictEqual(oldLeader.prevented, 0);

  const ran = [];
  sc.handle(ev({ code: "KeyA", key: "a", ctrlKey: true }), {});
  assert.strictEqual(sc.pending(), true);
  sc.handle(ev({ key: "," }), { palette: () => ran.push("palette") });
  assert.deepStrictEqual(ran, ["palette"]);
});

test("setLeader with an unusable spec keeps the default rather than disabling the key", () => {
  const sc = createShortcuts();
  sc.setLeader("ctrl+nonsense");
  assert.strictEqual(sc.leaderLabel(), "ctrl+b");
  assert.strictEqual(sc.handle(leader(), {}), true);
});

test("createShortcuts honours a leaderKey given up front", () => {
  const sc = createShortcuts({ leaderKey: "ctrl+t" });
  assert.strictEqual(sc.leaderLabel(), "ctrl+t");
  assert.strictEqual(sc.handle(ev({ code: "KeyT", key: "t", ctrlKey: true }), {}), true);
});

test("setLeader clears any pending state, so the change can't strand a half chord", () => {
  const sc = createShortcuts();
  sc.handle(leader(), {});
  sc.setLeader("ctrl+a");
  assert.strictEqual(sc.pending(), false);
});

test("handle tolerates missing handlers and a missing handler map", () => {
  const sc = createShortcuts();
  assert.strictEqual(sc.handle(leader()), true);
  assert.strictEqual(sc.handle(ev({ key: "," }), {}), true);
  sc.handle(leader(), {});
  assert.strictEqual(sc.handle(leader(), {}), true, "no literal handler is not an error");
});

test("an event with no preventDefault (a plain object) does not throw", () => {
  const sc = createShortcuts();
  assert.strictEqual(sc.handle({ code: "KeyB", key: "b", ctrlKey: true }, {}), true);
  assert.strictEqual(sc.handle({ key: "," }, {}), true);
});
