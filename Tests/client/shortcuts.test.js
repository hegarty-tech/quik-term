// Unit tests for Resources/remote/shortcuts.js.
import { test } from "node:test";
import assert from "node:assert/strict";
import { SHORTCUTS, matchShortcut, handleShortcut } from "../../Resources/remote/shortcuts.js";

/** A synthetic KeyboardEvent-like object; `code` is the physical key. */
function key(code, mods = {}) {
  return {
    code,
    ctrlKey: mods.ctrl ?? true,
    shiftKey: mods.shift ?? true,
    altKey: mods.alt ?? false,
    metaKey: mods.meta ?? false,
  };
}

test("SHORTCUTS has exactly the eight web bindings from the design doc", () => {
  assert.deepStrictEqual(SHORTCUTS.map((s) => s.action), [
    "new-tab", "close", "tab", "cycle-tab", "next-pane", "palette", "files", "help",
  ]);
  for (const row of SHORTCUTS) {
    assert.strictEqual(typeof row.label, "string");
    assert.strictEqual(typeof row.web, "string");
    assert.strictEqual(typeof row.desktop, "string");
    assert.strictEqual(typeof row.match, "function");
  }
});

test("each chord dispatches the right action name", () => {
  const cases = [
    ["KeyT", "new-tab"],
    ["KeyW", "close"],
    ["Tab", "cycle-tab"],
    ["BracketRight", "next-pane"],
    ["KeyP", "palette"],
    ["KeyF", "files"],
    ["KeyH", "help"],
  ];
  for (const [code, action] of cases) {
    assert.strictEqual(matchShortcut(key(code)), action, `code ${code} -> ${action}`);
  }
});

test("digit chords 1..9 dispatch tab-1..tab-9, keyed off the physical digit key", () => {
  for (let n = 1; n <= 9; n += 1) {
    assert.strictEqual(matchShortcut(key(`Digit${n}`)), `tab-${n}`);
  }
});

test("digit matching uses event.code, not the shifted event.key symbol", () => {
  // On a US layout, ctrl+shift+1 types "!" — `key` would be "!", not "1".
  // The matcher must not depend on that.
  const event = { code: "Digit3", key: "#", ctrlKey: true, shiftKey: true };
  assert.strictEqual(matchShortcut(event), "tab-3");
});

test("unmatched keys pass through untouched", () => {
  const cases = [
    key("KeyA"),                       // no binding at all
    key("KeyT", { shift: false }),     // missing shift
    key("KeyT", { ctrl: false }),      // missing ctrl
    key("KeyT", { alt: true }),        // extra modifier
    key("KeyT", { meta: true }),       // extra modifier
    key("Digit0"),                     // out of range
    { code: "KeyT" },                  // no modifiers at all
  ];
  for (const event of cases) {
    assert.strictEqual(matchShortcut(event), null, JSON.stringify(event));
  }
});

test("handleShortcut calls preventDefault/stopPropagation and the handler only on a match", () => {
  let prevented = 0;
  let stopped = 0;
  const event = { code: "KeyP", ctrlKey: true, shiftKey: true,
    preventDefault: () => { prevented += 1; }, stopPropagation: () => { stopped += 1; } };
  let ran = null;
  const handled = handleShortcut(event, { palette: (e) => { ran = e; } });
  assert.strictEqual(handled, true);
  assert.strictEqual(prevented, 1);
  assert.strictEqual(stopped, 1);
  assert.strictEqual(ran, event);
});

test("handleShortcut leaves an unmatched event alone: no preventDefault, no handler call", () => {
  let prevented = 0;
  const event = { code: "KeyA", ctrlKey: true, shiftKey: true,
    preventDefault: () => { prevented += 1; } };
  let ran = false;
  const handled = handleShortcut(event, { help: () => { ran = true; } });
  assert.strictEqual(handled, false);
  assert.strictEqual(prevented, 0);
  assert.strictEqual(ran, false);
});

test("handleShortcut tolerates a missing handler for a matched action", () => {
  const event = { code: "KeyH", ctrlKey: true, shiftKey: true };
  assert.strictEqual(handleShortcut(event, {}), true);
  assert.strictEqual(handleShortcut(event), true);
});
