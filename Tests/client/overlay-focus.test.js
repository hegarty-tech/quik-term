// Regression tests for the overlay focus defect found by driving the real
// client in a browser (task 15).
//
// What actually happened: all three overlays bound their keyboard handling to
// a bare `<div class="overlay">` backdrop and never focused it. A `<div>`
// with no `tabindex` cannot hold focus, so those handlers never ran. Opening
// the palette with `ctrl+shift+P` and typing `r` left the filter empty and
// put `r` on the shell's prompt; Escape did not dismiss anything; arrow keys
// scrolled the terminal. Only a mouse could operate the overlays.
//
// The existing suites missed it because they dispatched keydown *directly at
// the overlay root*, which assumes the very thing that was broken. These
// tests instead fire from `document.activeElement` and let the event bubble,
// the way a browser does — so an overlay that never takes focus sees nothing
// and the test fails.
import { test } from "node:test";
import assert from "node:assert/strict";
import { renderPalette } from "../../Resources/remote/palette.js";
import { renderFiles } from "../../Resources/remote/files.js";
import { renderHelp } from "../../Resources/remote/help.js";
import { caretOf, focusField, focusOverlayRoot } from "../../Resources/remote/overlay.js";
import { makeDocument } from "./fakedom.js";

/** A document whose focus starts on a stand-in for the terminal's textarea. */
function scene() {
  const doc = makeDocument();
  const terminal = doc.createElement("textarea");
  doc.activeElement = terminal;
  const root = doc.createElement("div");
  return { doc, root, terminal };
}

function payload() {
  return {
    commands: [{ id: "c1", name: "Build", detail: "npm run build" },
               { id: "c2", name: "Test", detail: "npm test" }],
    savedTabs: [{ id: "t1", name: "Job Costing", detail: "open saved tab", color: "teal" }],
    actions: [{ id: "reload-config", name: "Reload Config", detail: "re-read config.toml" }],
  };
}

const listing = {
  path: "/tmp", parent: "/",
  entries: [{ name: "b.txt", dir: false }, { name: "alpha", dir: true }],
};

// --- the defect itself ------------------------------------------------------

test("opening the palette moves focus off the terminal and onto its filter", () => {
  const { doc, root, terminal } = scene();
  const { input } = renderPalette(root, { payload: payload() });
  assert.notStrictEqual(doc.activeElement, terminal,
    "focus stayed on the terminal: keystrokes meant for the palette go to the shell");
  assert.strictEqual(doc.activeElement, input);
});

test("opening the file browser moves focus onto its backdrop", () => {
  const { doc, root, terminal } = scene();
  renderFiles(root, { listing });
  assert.notStrictEqual(doc.activeElement, terminal);
  assert.strictEqual(doc.activeElement, root);
});

test("opening help moves focus onto its backdrop", () => {
  const { doc, root, terminal } = scene();
  renderHelp(root, {});
  assert.notStrictEqual(doc.activeElement, terminal);
  assert.strictEqual(doc.activeElement, root);
});

// --- consequences: keys reach the overlay, fired the way a browser fires them

test("Escape typed straight after opening the palette closes it", () => {
  const { doc, root } = scene();
  let closed = 0;
  renderPalette(root, { payload: payload() }, { onClose: () => { closed += 1; } });
  doc.keydown({ key: "Escape" });
  assert.strictEqual(closed, 1);
});

test("Escape typed straight after opening the file browser closes it", () => {
  const { doc, root } = scene();
  let closed = 0;
  renderFiles(root, { listing }, { onClose: () => { closed += 1; } });
  doc.keydown({ key: "Escape" });
  assert.strictEqual(closed, 1);
});

test("Escape typed straight after opening help closes it", () => {
  const { doc, root } = scene();
  let closed = 0;
  renderHelp(root, { onClose: () => { closed += 1; } });
  doc.keydown({ key: "Escape" });
  assert.strictEqual(closed, 1);
});

test("arrow keys navigate the palette without clicking it first", () => {
  const { doc, root } = scene();
  const seen = [];
  renderPalette(root, { payload: payload(), selectedIndex: 0 },
                { onSelectIndex: (i) => seen.push(i) });
  doc.keydown({ key: "ArrowDown" });
  assert.deepStrictEqual(seen, [1]);
});

test("arrow keys navigate the file browser without clicking it first", () => {
  const { doc, root } = scene();
  const seen = [];
  renderFiles(root, { listing, selectedIndex: 0 }, { onSelectIndex: (i) => seen.push(i) });
  doc.keydown({ key: "ArrowDown" });
  assert.deepStrictEqual(seen, [1]);
});

// --- the second defect: handlers stacked on every re-render -----------------

test("re-rendering the palette replaces its key handler instead of stacking one", () => {
  // Every keystroke re-renders the palette. With addEventListener, the third
  // render meant one ArrowDown fired three handlers and the selection jumped.
  const { doc, root } = scene();
  const seen = [];
  const handlers = { onSelectIndex: (i) => seen.push(i) };
  for (let i = 0; i < 3; i += 1) {
    renderPalette(root, { payload: payload(), selectedIndex: 0 }, handlers);
  }
  doc.keydown({ key: "ArrowDown" });
  assert.deepStrictEqual(seen, [1], "one keypress must move the selection exactly once");
});

test("re-rendering the file browser replaces its key handler instead of stacking one", () => {
  const { doc, root } = scene();
  const seen = [];
  const handlers = { onSelectIndex: (i) => seen.push(i) };
  for (let i = 0; i < 3; i += 1) {
    renderFiles(root, { listing, selectedIndex: 0 }, handlers);
  }
  doc.keydown({ key: "ArrowDown" });
  assert.deepStrictEqual(seen, [1]);
});

test("re-rendering help replaces its key handler instead of stacking one", () => {
  const { doc, root } = scene();
  let closed = 0;
  for (let i = 0; i < 3; i += 1) renderHelp(root, { onClose: () => { closed += 1; } });
  doc.keydown({ key: "Escape" });
  assert.strictEqual(closed, 1);
});

// --- typing survives the re-render the keystroke triggers -------------------

test("the palette filter keeps focus and caret across the re-render each keystroke causes", () => {
  const { doc, root } = scene();
  const first = renderPalette(root, { payload: payload(), query: "" });
  assert.strictEqual(doc.activeElement, first.input);

  // The browser puts the typed characters and the caret into the live input
  // before `oninput` fires; app.js then re-renders with the new query.
  first.input.value = "bui";
  first.input.setSelectionRange(3, 3);
  const second = renderPalette(root, { payload: payload(), query: "bui" });

  assert.strictEqual(doc.activeElement, second.input,
    "focus must survive the re-render or typing stops after one character");
  assert.strictEqual(second.input.selectionStart, 3);
});

test("a caret parked mid-query is preserved rather than snapped to the end", () => {
  const { doc, root } = scene();
  const first = renderPalette(root, { payload: payload(), query: "build" });
  first.input.setSelectionRange(2, 2);
  const second = renderPalette(root, { payload: payload(), query: "build" });
  assert.strictEqual(second.input.selectionStart, 2);
  assert.strictEqual(doc.activeElement, second.input);
});

test("a freshly opened filter puts its caret at the end of any pre-filled query", () => {
  const { root } = scene();
  const { input } = renderPalette(root, { payload: payload(), query: "test" });
  assert.strictEqual(input.selectionStart, 4);
});

test("switching into the Save Tab As… prompt moves focus to the name field", () => {
  const { doc, root } = scene();
  renderPalette(root, { payload: payload() });
  renderPalette(root, { payload: payload(), prompting: true, promptValue: "" });
  const prompt = root.querySelector(".palette-prompt-input");
  assert.ok(prompt, "the prompt field should exist while prompting");
  assert.strictEqual(doc.activeElement, prompt);
});

test("leaving the prompt returns focus to the filter", () => {
  const { doc, root } = scene();
  renderPalette(root, { payload: payload(), prompting: true });
  const back = renderPalette(root, { payload: payload(), prompting: false });
  assert.strictEqual(doc.activeElement, back.input);
});

// --- the helpers themselves -------------------------------------------------

test("focusOverlayRoot declares tabindex on a plain div so it can actually take focus", () => {
  // A <div> reports `tabIndex === -1` while being unfocusable, so the
  // attribute — not the property — is what has to be checked and set. The
  // first version of this fix keyed off the property, shipped an overlay
  // that was still keyboard-dead, and was only caught back in the browser.
  const { doc, root } = scene();
  assert.strictEqual(root.tabIndex, -1, "a bare div already reads as -1");
  assert.strictEqual(root.hasAttribute("tabindex"), false);
  focusOverlayRoot(root);
  assert.strictEqual(root.hasAttribute("tabindex"), true,
    "without a declared tabindex the backdrop cannot receive keydown at all");
  assert.strictEqual(root.getAttribute("tabindex"), "-1", "never a tab stop");
  assert.strictEqual(doc.activeElement, root);
});

test("focusOverlayRoot leaves an already-declared tabindex alone", () => {
  const { doc, root } = scene();
  root.setAttribute("tabindex", "0");
  focusOverlayRoot(root);
  assert.strictEqual(root.getAttribute("tabindex"), "0");
  assert.strictEqual(doc.activeElement, root);
});

test("focusOverlayRoot tolerates a missing root", () => {
  assert.doesNotThrow(() => focusOverlayRoot(null));
});

test("focusField defaults the caret to the end of the value", () => {
  const doc = makeDocument();
  const field = doc.createElement("input");
  field.value = "hello";
  focusField(field);
  assert.strictEqual(field.selectionStart, 5);
  assert.strictEqual(doc.activeElement, field);
});

test("focusField tolerates a missing field", () => {
  assert.doesNotThrow(() => focusField(null));
  assert.doesNotThrow(() => focusField(undefined, 3));
});

test("caretOf returns null for a field that does not hold focus", () => {
  const doc = makeDocument();
  const a = doc.createElement("input");
  const b = doc.createElement("input");
  a.setSelectionRange(2, 2);
  assert.strictEqual(caretOf(a, b), null);
  assert.strictEqual(caretOf(a, a), 2);
  assert.strictEqual(caretOf(null, null), null);
});
