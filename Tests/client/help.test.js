// Unit tests for Resources/remote/help.js.
//
// The overlay is generated straight from shortcuts.js's SHORTCUTS table —
// that's the point of this module, not an optimisation — so these tests
// pin the rendered rows to that table rather than to a hand-written list.
import { test } from "node:test";
import assert from "node:assert/strict";
import { renderHelp } from "../../Resources/remote/help.js";
import { SHORTCUTS, webLabel } from "../../Resources/remote/shortcuts.js";
import { makeElement } from "./fakedom.js";

test("renderHelp renders exactly one row per SHORTCUTS entry, in order", () => {
  const root = makeElement("div");
  renderHelp(root);
  const rows = root.querySelectorAll(".help-row");
  assert.deepStrictEqual(rows.map((r) => r.dataset.action), SHORTCUTS.map((s) => s.action));
});

test("each row shows the action's label plus its leader binding and desktop chord", () => {
  const root = makeElement("div");
  renderHelp(root);
  const rows = root.querySelectorAll(".help-row");
  for (const [row, spec] of rows.map((r, i) => [r, SHORTCUTS[i]])) {
    assert.ok(row.textContent.includes(spec.label), `missing label ${spec.label}`);
    assert.ok(row.textContent.includes(webLabel(spec)), `missing binding ${webLabel(spec)}`);
    assert.ok(row.textContent.includes(spec.desktop), `missing desktop chord ${spec.desktop}`);
  }
});

test("every web binding reads 'leader then <key>' — no ctrl+shift chord survives", () => {
  const root = makeElement("div");
  renderHelp(root);
  for (const cell of root.querySelectorAll(".help-web")) {
    assert.match(cell.textContent, /^leader then /);
  }
});

test("the note names the configured leader and explains the double press", () => {
  const root = makeElement("div");
  renderHelp(root);
  const note = root.querySelector(".help-note");
  assert.ok(note, "expected a .help-note element");
  assert.match(note.textContent, /ctrl\+b/, "the default leader must be named");
  assert.match(note.textContent, /twice/i, "the literal-leader rule must be stated");
});

test("a custom leader is named in the note instead of the default", () => {
  const root = makeElement("div");
  renderHelp(root, { leader: "ctrl+a" });
  const note = root.querySelector(".help-note");
  assert.match(note.textContent, /ctrl\+a/);
  assert.doesNotMatch(note.textContent, /ctrl\+b/);
});

test("renders a note that desktop cmd+... equivalents differ", () => {
  const root = makeElement("div");
  renderHelp(root);
  const note = root.querySelector(".help-desktop-note");
  assert.ok(note, "expected a .help-desktop-note element");
  assert.match(note.textContent, /desktop/i);
  assert.match(note.textContent, /cmd/i);
});

test("re-rendering replaces the previous panel instead of appending", () => {
  const root = makeElement("div");
  renderHelp(root);
  renderHelp(root);
  assert.strictEqual(root.querySelectorAll(".help-row").length, SHORTCUTS.length);
});

test("Esc dismisses the overlay", () => {
  const root = makeElement("div");
  let closed = 0;
  renderHelp(root, { onClose: () => { closed += 1; } });
  root.dispatch("keydown", { key: "Escape" });
  assert.strictEqual(closed, 1);
});

test("a non-Escape key does not dismiss", () => {
  const root = makeElement("div");
  let closed = 0;
  renderHelp(root, { onClose: () => { closed += 1; } });
  root.dispatch("keydown", { key: "a" });
  assert.strictEqual(closed, 0);
});

test("clicking the backdrop (root itself) dismisses; clicking the panel does not", () => {
  const root = makeElement("div");
  let closed = 0;
  renderHelp(root, { onClose: () => { closed += 1; } });
  const panel = root.querySelector(".overlay-panel");
  panel.click();
  assert.strictEqual(closed, 0, "a click on the panel must not bubble-close it");
  root.click();
  assert.strictEqual(closed, 1);
});

test("renderHelp tolerates no handlers at all", () => {
  const root = makeElement("div");
  renderHelp(root);
  root.dispatch("keydown", { key: "Escape" });
  root.click();
});
