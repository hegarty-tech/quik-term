// Unit tests for Resources/remote/state.js: the `sessions` model.
import { test } from "node:test";
import assert from "node:assert/strict";
import { parseSessions } from "../../Resources/remote/state.js";

test("parseSessions maps tabs and panes to the client shape", () => {
  const msg = {
    type: "sessions",
    tabs: [
      {
        id: "tab-1",
        position: 0,
        title: "Job Costing",
        active: true,
        color: "teal",
        layout: { leaf: { pane: "%1" } },
        panes: [
          { id: "%1", name: "%1", pwd: "/tmp", busy: false, focused: true, width: 80, height: 24 },
        ],
      },
    ],
  };
  const result = parseSessions(msg);
  assert.deepStrictEqual(result, {
    edge: null,
    tabs: [
      {
        id: "tab-1",
        title: "Job Costing",
        color: "teal",
        layout: { leaf: { pane: "%1" } },
        panes: [
          { id: "%1", title: "%1", pwd: "/tmp", busy: false, focused: true },
        ],
      },
    ],
  });
});

test("pane title prefers the custom title over name and id", () => {
  const msg = {
    tabs: [
      {
        id: "t1", title: "Tab", panes: [
          { id: "%1", name: "%1", title: "Build", busy: false, focused: false, width: 1, height: 1 },
        ],
      },
    ],
  };
  const result = parseSessions(msg);
  assert.strictEqual(result.tabs[0].panes[0].title, "Build");
});

test("pane title falls back to name, then id, when no custom title is set", () => {
  const withName = parseSessions({
    tabs: [{ id: "t1", title: "Tab", panes: [{ id: "%1", name: "shell", busy: false, focused: false, width: 1, height: 1 }] }],
  });
  assert.strictEqual(withName.tabs[0].panes[0].title, "shell");

  const withNeither = parseSessions({
    tabs: [{ id: "t1", title: "Tab", panes: [{ id: "%1", busy: false, focused: false, width: 1, height: 1 }] }],
  });
  assert.strictEqual(withNeither.tabs[0].panes[0].title, "%1");
});

test("color and layout default to null when absent (unsplit tab, no color set)", () => {
  const result = parseSessions({
    tabs: [{ id: "t1", title: "Tab", panes: [] }],
  });
  assert.strictEqual(result.tabs[0].color, null);
  assert.strictEqual(result.tabs[0].layout, null);
  assert.deepStrictEqual(result.tabs[0].panes, []);
});

test("a message with no tabs field produces an empty tab list", () => {
  assert.deepStrictEqual(parseSessions({ type: "sessions" }), { edge: null, tabs: [] });
});

test("the window edge is carried through: it decides where the tab strip goes", () => {
  for (const edge of ["top", "bottom", "left", "right"]) {
    assert.strictEqual(parseSessions({ edge, tabs: [] }).edge, edge);
  }
});

test("an absent edge is null, so the client keeps its horizontal default", () => {
  assert.strictEqual(parseSessions({ tabs: [] }).edge, null);
  assert.strictEqual(parseSessions({ edge: undefined, tabs: [] }).edge, null);
});
