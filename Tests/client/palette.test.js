// Unit tests for Resources/remote/palette.js.
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  filterEntries, buildSections, flattenSections, paletteRunMessage,
  renderPalette, SAVE_TAB_ENTRY,
} from "../../Resources/remote/palette.js";
import { makeElement } from "./fakedom.js";

function payload() {
  return {
    commands: [
      { id: "c1", name: "Build", detail: "npm run build", color: null },
      { id: "c2", name: "Test", detail: "npm test", color: null },
    ],
    savedTabs: [
      { id: "t1", name: "Job Costing", detail: "open saved tab — a · b", color: "teal" },
    ],
    actions: [
      { id: "reload-config", name: "Reload Config", detail: "re-read config.toml and apply it", color: null },
    ],
  };
}

test("filterEntries matches name case-insensitively", () => {
  const entries = [{ id: "1", name: "Build", detail: "npm run build" }];
  assert.deepStrictEqual(filterEntries(entries, "BUI"), entries);
  assert.deepStrictEqual(filterEntries(entries, "bui"), entries);
});

test("filterEntries matches detail case-insensitively", () => {
  const entries = [{ id: "1", name: "Build", detail: "npm run build" }];
  assert.deepStrictEqual(filterEntries(entries, "RUN BUILD"), entries);
});

test("filterEntries excludes non-matches and an empty query matches everything", () => {
  const entries = [
    { id: "1", name: "Build", detail: "npm run build" },
    { id: "2", name: "Test", detail: "npm test" },
  ];
  assert.deepStrictEqual(filterEntries(entries, "test"), [entries[1]]);
  assert.deepStrictEqual(filterEntries(entries, ""), entries);
  assert.deepStrictEqual(filterEntries(entries, "   "), entries);
  assert.deepStrictEqual(filterEntries(entries, "xyz"), []);
});

test("buildSections tags each entry with its palette-run kind", () => {
  const sections = buildSections(payload(), "");
  const [commands, savedTabs, actions] = sections;
  assert.strictEqual(commands.title, "Commands");
  assert.deepStrictEqual(commands.entries.map((e) => e.kind), ["command", "command"]);
  assert.strictEqual(savedTabs.title, "Saved Tabs");
  assert.deepStrictEqual(savedTabs.entries.map((e) => e.kind), ["saved-tab"]);
  assert.strictEqual(actions.title, "Actions");
  // Reload Config (server) plus the client-only Save Tab As… row.
  assert.deepStrictEqual(actions.entries.map((e) => e.name), ["Reload Config", "Save Tab As…"]);
  assert.deepStrictEqual(actions.entries.map((e) => e.kind), ["action", "save-tab"]);
});

test("buildSections filters within every section, including the injected Save Tab row", () => {
  // "tab as" (not just "save") avoids also matching the saved tab's own
  // detail text, "open saved tab — …".
  const sections = buildSections(payload(), "tab as");
  assert.deepStrictEqual(flattenSections(sections).map((e) => e.name), ["Save Tab As…"]);
});

test("buildSections filters by name and by detail across sections", () => {
  const byName = flattenSections(buildSections(payload(), "job costing"));
  assert.deepStrictEqual(byName.map((e) => e.name), ["Job Costing"]);

  const byDetail = flattenSections(buildSections(payload(), "config.toml"));
  assert.deepStrictEqual(byDetail.map((e) => e.name), ["Reload Config"]);
});

test("paletteRunMessage: a command targets the focused pane's live stream", () => {
  const entry = { kind: "command", id: "c1" };
  assert.deepStrictEqual(
    paletteRunMessage(entry, { streamId: 4 }),
    { type: "palette-run", kind: "command", id: "c1", streamId: 4 },
  );
});

test("paletteRunMessage: saved-tab and action need only their id", () => {
  assert.deepStrictEqual(
    paletteRunMessage({ kind: "saved-tab", id: "t1" }),
    { type: "palette-run", kind: "saved-tab", id: "t1" },
  );
  assert.deepStrictEqual(
    paletteRunMessage({ kind: "action", id: "reload-config" }),
    { type: "palette-run", kind: "action", id: "reload-config" },
  );
});

test("paletteRunMessage: save-tab requires a non-empty (trimmed) name", () => {
  const entry = { kind: "save-tab", id: SAVE_TAB_ENTRY.id };
  assert.strictEqual(paletteRunMessage(entry, { promptedName: "" }), null);
  assert.strictEqual(paletteRunMessage(entry, { promptedName: "   " }), null);
  assert.strictEqual(paletteRunMessage(entry), null);
  assert.deepStrictEqual(
    paletteRunMessage(entry, { promptedName: "  Deploy  " }),
    { type: "palette-run", kind: "save-tab", name: "Deploy" },
  );
});

test("paletteRunMessage: null entry or unknown kind yields null", () => {
  assert.strictEqual(paletteRunMessage(null), null);
  assert.strictEqual(paletteRunMessage({ kind: "mystery", id: "x" }), null);
});

test("renderPalette draws a section header and row per matching entry", () => {
  const root = makeElement("div");
  renderPalette(root, { payload: payload() });
  const headers = root.querySelectorAll(".palette-section-header").map((h) => h.textContent);
  assert.deepStrictEqual(headers, ["Commands", "Saved Tabs", "Actions"]);
  const rows = root.querySelectorAll(".palette-row");
  // 2 commands + 1 saved tab + 2 actions (server's Reload Config plus the
  // client-injected Save Tab As…).
  assert.strictEqual(rows.length, 5);
});

test("typing in the filter input calls onQueryChange", () => {
  const root = makeElement("div");
  let seen = null;
  const { input } = renderPalette(root, { payload: payload() }, { onQueryChange: (v) => { seen = v; } });
  input.value = "build";
  input.dispatch("input", { target: input });
  assert.strictEqual(seen, "build");
});

test("clicking a row selects and runs it", () => {
  const root = makeElement("div");
  let selected = null;
  let ran = null;
  renderPalette(root, { payload: payload() }, {
    onSelectIndex: (i) => { selected = i; },
    onRun: (entry) => { ran = entry; },
  });
  const row = root.querySelectorAll(".palette-row")[1]; // second command, "Test"
  row.click();
  assert.strictEqual(selected, 1);
  assert.strictEqual(ran.name, "Test");
  assert.strictEqual(ran.kind, "command");
});

test("Enter runs the currently selected row", () => {
  const root = makeElement("div");
  let ran = null;
  renderPalette(root, { payload: payload(), selectedIndex: 2 }, { onRun: (entry) => { ran = entry; } });
  root.dispatch("keydown", { key: "Enter" });
  assert.strictEqual(ran.name, "Job Costing");
});

test("ArrowDown/ArrowUp move the selection via onSelectIndex", () => {
  const root = makeElement("div");
  const seen = [];
  renderPalette(root, { payload: payload(), selectedIndex: 0 }, { onSelectIndex: (i) => seen.push(i) });
  root.dispatch("keydown", { key: "ArrowDown" });
  root.dispatch("keydown", { key: "ArrowUp" });
  assert.deepStrictEqual(seen, [1, 0]);
});

test("Esc closes the overlay when not prompting", () => {
  const root = makeElement("div");
  let closed = 0;
  renderPalette(root, { payload: payload() }, { onClose: () => { closed += 1; } });
  root.dispatch("keydown", { key: "Escape" });
  assert.strictEqual(closed, 1);
});

test("while prompting, Esc cancels the prompt instead of closing", () => {
  const root = makeElement("div");
  let closed = 0;
  let cancelled = 0;
  renderPalette(root, { payload: payload(), prompting: true }, {
    onClose: () => { closed += 1; },
    onCancelPrompt: () => { cancelled += 1; },
  });
  root.dispatch("keydown", { key: "Escape" });
  assert.strictEqual(cancelled, 1);
  assert.strictEqual(closed, 0);
});

test("while prompting, Enter submits the prompt instead of running a row", () => {
  const root = makeElement("div");
  let submitted = 0;
  let ran = 0;
  renderPalette(root, { payload: payload(), prompting: true, promptValue: "Deploy" }, {
    onSubmitPrompt: () => { submitted += 1; },
    onRun: () => { ran += 1; },
  });
  root.dispatch("keydown", { key: "Enter" });
  assert.strictEqual(submitted, 1);
  assert.strictEqual(ran, 0);
});

test("an error renders inline without hiding the list", () => {
  const root = makeElement("div");
  renderPalette(root, { payload: payload(), error: "no such command" });
  const err = root.querySelector(".palette-error");
  assert.ok(err);
  assert.strictEqual(err.textContent, "no such command");
  assert.ok(root.querySelectorAll(".palette-row").length > 0);
});

test("clicking outside the panel (root itself) closes; no handlers required", () => {
  const root = makeElement("div");
  let closed = 0;
  renderPalette(root, { payload: payload() }, { onClose: () => { closed += 1; } });
  root.click();
  assert.strictEqual(closed, 1);
  renderPalette(root, { payload: payload() });
  root.click();
});
