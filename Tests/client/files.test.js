// Unit tests for Resources/remote/files.js.
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  sortEntries, joinPath, buildRows, activateMessage, parentListMessage, renderFiles,
} from "../../Resources/remote/files.js";
import { makeElement } from "./fakedom.js";

function listing(overrides = {}) {
  return {
    path: "/Users/bill",
    parent: "/Users",
    entries: [
      { name: "b.txt", dir: false },
      { name: "Docs", dir: true },
      { name: "a.txt", dir: false },
      { name: "archive", dir: true },
    ],
    ...overrides,
  };
}

test("sortEntries puts directories before files, then case-insensitive by name", () => {
  const sorted = sortEntries(listing().entries);
  assert.deepStrictEqual(sorted.map((e) => e.name), ["archive", "Docs", "a.txt", "b.txt"]);
});

test("joinPath handles the filesystem root and an ordinary directory", () => {
  assert.strictEqual(joinPath("/", "etc"), "/etc");
  assert.strictEqual(joinPath("/Users/bill", "Docs"), "/Users/bill/Docs");
  assert.strictEqual(joinPath("/Users/bill/", "Docs"), "/Users/bill/Docs");
});

test("buildRows renders dirs before files, with a leading '..' row when a parent exists", () => {
  const rows = buildRows(listing());
  assert.deepStrictEqual(rows, [
    { kind: "up" },
    { kind: "dir", name: "archive" },
    { kind: "dir", name: "Docs" },
    { kind: "file", name: "a.txt" },
    { kind: "file", name: "b.txt" },
  ]);
});

test("buildRows omits the '..' row at the filesystem root (no parent)", () => {
  const rows = buildRows(listing({ parent: null }));
  assert.strictEqual(rows[0].kind, "dir");
  assert.ok(!rows.some((r) => r.kind === "up"));
});

test("buildRows on a null listing is an empty list", () => {
  assert.deepStrictEqual(buildRows(null), []);
});

test("activateMessage: Enter on a dir emits fs-cd with the focused stream id", () => {
  const row = { kind: "dir", name: "Docs" };
  assert.deepStrictEqual(
    activateMessage(row, { path: "/Users/bill", streamId: 5 }),
    { type: "fs-cd", streamId: 5, path: "/Users/bill/Docs" },
  );
});

test("activateMessage: Enter on a file emits fs-open", () => {
  const row = { kind: "file", name: "a.txt" };
  assert.deepStrictEqual(
    activateMessage(row, { path: "/Users/bill" }),
    { type: "fs-open", path: "/Users/bill/a.txt" },
  );
});

test("activateMessage: the '..' row and a null row have no message of their own", () => {
  assert.strictEqual(activateMessage({ kind: "up" }, { path: "/Users/bill" }), null);
  assert.strictEqual(activateMessage(null, { path: "/Users/bill" }), null);
});

test("parentListMessage re-lists the parent, or is null at the filesystem root", () => {
  assert.deepStrictEqual(parentListMessage(listing()), { type: "fs-list", path: "/Users" });
  assert.strictEqual(parentListMessage(listing({ parent: null })), null);
  assert.strictEqual(parentListMessage(null), null);
});

test("renderFiles draws dirs before files, in the same order as buildRows", () => {
  const root = makeElement("div");
  renderFiles(root, { listing: listing() });
  const rows = root.querySelectorAll(".files-row");
  assert.deepStrictEqual(rows.map((r) => r.dataset.kind), ["up", "dir", "dir", "file", "file"]);
  assert.deepStrictEqual(rows.map((r) => r.dataset.name), [undefined, "archive", "Docs", "a.txt", "b.txt"]);
});

test("Enter on a dir row calls onActivate with a dir row, not onUp", () => {
  const root = makeElement("div");
  let activated = null;
  let up = 0;
  renderFiles(root, { listing: listing(), selectedIndex: 1 }, { // index 1 = "archive" (a dir)
    onActivate: (row) => { activated = row; },
    onUp: () => { up += 1; },
  });
  root.dispatch("keydown", { key: "Enter" });
  assert.deepStrictEqual(activated, { kind: "dir", name: "archive" });
  assert.strictEqual(up, 0);
});

test("Enter on the '..' row calls onUp, not onActivate", () => {
  const root = makeElement("div");
  let activated = null;
  let up = 0;
  renderFiles(root, { listing: listing(), selectedIndex: 0 }, {
    onActivate: (row) => { activated = row; },
    onUp: () => { up += 1; },
  });
  root.dispatch("keydown", { key: "Enter" });
  assert.strictEqual(up, 1);
  assert.strictEqual(activated, null);
});

test("clicking a file row activates it", () => {
  const root = makeElement("div");
  let activated = null;
  renderFiles(root, { listing: listing() }, { onActivate: (row) => { activated = row; } });
  const fileRow = root.querySelectorAll(".files-row").find((r) => r.dataset.name === "a.txt");
  fileRow.click();
  assert.deepStrictEqual(activated, { kind: "file", name: "a.txt" });
});

test("cmd+ArrowUp re-roots at the parent via onUp", () => {
  const root = makeElement("div");
  let up = 0;
  renderFiles(root, { listing: listing() }, { onUp: () => { up += 1; } });
  root.dispatch("keydown", { key: "ArrowUp", metaKey: true });
  assert.strictEqual(up, 1);
});

test("cmd+ArrowUp at the filesystem root (no parent) does nothing", () => {
  const root = makeElement("div");
  let up = 0;
  renderFiles(root, { listing: listing({ parent: null }) }, { onUp: () => { up += 1; } });
  root.dispatch("keydown", { key: "ArrowUp", metaKey: true });
  assert.strictEqual(up, 0);
});

test("ArrowDown/ArrowUp move the selection via onSelectIndex", () => {
  // renderFiles computes each row index off the `selectedIndex` it was
  // called with; a real caller re-renders after every onSelectIndex (as
  // app.js does), which this single render doesn't simulate — so both
  // keydowns here are relative to the same starting index, 0.
  const root = makeElement("div");
  const seen = [];
  renderFiles(root, { listing: listing(), selectedIndex: 0 }, { onSelectIndex: (i) => seen.push(i) });
  root.dispatch("keydown", { key: "ArrowDown" });
  root.dispatch("keydown", { key: "ArrowUp" });
  assert.deepStrictEqual(seen, [1, 0]);
});

test("Esc closes the overlay", () => {
  const root = makeElement("div");
  let closed = 0;
  renderFiles(root, { listing: listing() }, { onClose: () => { closed += 1; } });
  root.dispatch("keydown", { key: "Escape" });
  assert.strictEqual(closed, 1);
});

test("an fs error sets an inline message without closing the overlay", () => {
  const root = makeElement("div");
  let closed = 0;
  renderFiles(root, { listing: listing(), error: "permission denied" }, { onClose: () => { closed += 1; } });
  const err = root.querySelector(".files-error");
  assert.ok(err, "expected a .files-error element");
  assert.strictEqual(err.textContent, "permission denied");
  // The overlay stays usable: the listing is still rendered and nothing
  // auto-closed it.
  assert.strictEqual(root.querySelectorAll(".files-row").length, 5);
  assert.strictEqual(closed, 0);
});

test("clicking outside the panel (root itself) closes", () => {
  const root = makeElement("div");
  let closed = 0;
  renderFiles(root, { listing: listing() }, { onClose: () => { closed += 1; } });
  root.click();
  assert.strictEqual(closed, 1);
});

test("renderFiles tolerates a null listing (still loading) and no handlers", () => {
  const root = makeElement("div");
  renderFiles(root, {});
  assert.strictEqual(root.querySelectorAll(".files-row").length, 0);
  assert.ok(root.querySelector(".files-empty"));
  root.dispatch("keydown", { key: "Enter" });
  root.click();
});
