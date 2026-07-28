// Unit tests for Resources/remote/layout.js: turning a tab's LayoutNode
// tree into boxes, and rendering those boxes as nested flex containers.
import { test } from "node:test";
import assert from "node:assert/strict";
import { layoutToBoxes, renderLayout, DIVIDER_PX, COLLAPSE_BELOW_PX } from "../../Resources/remote/layout.js";
import { makeElement } from "./fakedom.js";

// A literal frame captured from the Swift encoder: this exact string is
// what `LayoutNode.encode(to:)` in Sources/QuikTermControl/ControlProtocol.swift
// produces for
//
//   .split(sideBySide: true, ratio: 0.4,
//          first: .leaf(pane: "%1"),
//          second: .split(sideBySide: false, ratio: 0.5,
//                         first: .leaf(pane: "%2"), second: .leaf(pane: "%3")))
//
// Asserting against the literal rather than round-tripping through a JS
// encoder of our own is the point: the Swift tests only check the tree
// structurally, so this is what actually pins the single-key-container wire
// contract (`{"leaf":{"pane":…}}` / `{"split":{…}}`). If Swift ever switches
// to Swift's default enum encoding, this test fails and the client doesn't
// silently render an empty tab.
const CAPTURED_LAYOUT_JSON =
  '{"split":{"first":{"leaf":{"pane":"%1"}},"ratio":0.4,"second":' +
  '{"split":{"first":{"leaf":{"pane":"%2"}},"ratio":0.5,' +
  '"second":{"leaf":{"pane":"%3"}},"sideBySide":false}},"sideBySide":true}}';

/** The same tree, built here for the tests that don't care about the wire. */
function nestedTree() {
  return {
    split: {
      sideBySide: true, ratio: 0.4,
      first: { leaf: { pane: "%1" } },
      second: {
        split: {
          sideBySide: false, ratio: 0.5,
          first: { leaf: { pane: "%2" } },
          second: { leaf: { pane: "%3" } },
        },
      },
    },
  };
}

test("the captured wire payload parses into the panes in visual order", () => {
  const boxes = layoutToBoxes(JSON.parse(CAPTURED_LAYOUT_JSON), { width: 1000, height: 600 });
  assert.deepStrictEqual(boxes.map((b) => b.paneId), ["%1", "%2", "%3"]);
  assert.deepStrictEqual(boxes.map((b) => b.flexPath), [[0], [1, 0], [1, 1]]);
  assert.deepStrictEqual(boxes.map((b) => b.ratio), [0.4, 0.5, 0.5]);
  assert.deepStrictEqual(boxes.map((b) => b.sideBySide), [true, false, false]);
});

test("a leaf under an unknown container shape yields no boxes rather than throwing", () => {
  assert.deepStrictEqual(layoutToBoxes({ pane: "%1" }, { width: 800, height: 600 }), []);
  assert.deepStrictEqual(layoutToBoxes(null, { width: 800, height: 600 }), []);
  assert.deepStrictEqual(layoutToBoxes(undefined, {}), []);
});

test("a single leaf is one full-size box", () => {
  const boxes = layoutToBoxes({ leaf: { pane: "%9" } }, { width: 800, height: 600 });
  assert.strictEqual(boxes.length, 1);
  assert.deepStrictEqual(boxes[0], {
    paneId: "%9", flexPath: [], sideBySide: true, ratio: 1,
    width: 800, height: 600, visible: true,
  });
});

test("box pixel sizes follow the ratios, minus the dividers", () => {
  const boxes = layoutToBoxes(nestedTree(), { width: 1004, height: 604 });
  const [a, b, c] = boxes;
  // Outer split is side by side: 1004 - 4 divider = 1000 usable width.
  assert.strictEqual(a.width, 400);
  assert.strictEqual(a.height, 604);
  // Inner split stacks inside the outer's second child (600 wide),
  // splitting 604 - 4 = 600 of height evenly.
  assert.strictEqual(b.width, 600);
  assert.strictEqual(c.width, 600);
  assert.strictEqual(b.height, 300);
  assert.strictEqual(c.height, 300);
  assert.strictEqual(a.width + c.width + DIVIDER_PX, 1004);
  assert.strictEqual(b.height + c.height + DIVIDER_PX, 604);
});

test("every box is visible when the viewport is wide", () => {
  const boxes = layoutToBoxes(nestedTree(), { width: COLLAPSE_BELOW_PX, height: 600, focusedPane: "%2" });
  assert.deepStrictEqual(boxes.map((b) => b.visible), [true, true, true]);
});

test("narrow mode still returns every pane but marks exactly one visible", () => {
  const boxes = layoutToBoxes(nestedTree(), { width: 390, height: 700, focusedPane: "%2" });
  assert.deepStrictEqual(boxes.map((b) => b.paneId), ["%1", "%2", "%3"], "the caller needs every pane for the switcher");
  assert.deepStrictEqual(boxes.map((b) => b.visible), [false, true, false]);
  assert.strictEqual(boxes.filter((b) => b.visible).length, 1);
});

test("the one visible narrow box gets the whole viewport", () => {
  const boxes = layoutToBoxes(nestedTree(), { width: 390, height: 700, focusedPane: "%3" });
  const shown = boxes.find((b) => b.visible);
  assert.strictEqual(shown.paneId, "%3");
  assert.strictEqual(shown.width, 390);
  assert.strictEqual(shown.height, 700);
});

test("narrow mode falls back to the first pane when the focus is unknown", () => {
  for (const focusedPane of [undefined, null, "%404"]) {
    const boxes = layoutToBoxes(nestedTree(), { width: 390, height: 700, focusedPane });
    assert.deepStrictEqual(boxes.map((b) => b.visible), [true, false, false]);
  }
});

test("the collapse threshold is configurable", () => {
  const wide = layoutToBoxes(nestedTree(), { width: 500, height: 600, collapseBelow: 400 });
  assert.deepStrictEqual(wide.map((b) => b.visible), [true, true, true]);
  const narrow = layoutToBoxes(nestedTree(), { width: 500, height: 600, collapseBelow: 900 });
  assert.strictEqual(narrow.filter((b) => b.visible).length, 1);
});

test("renderLayout returns one element per visible leaf, keyed by pane id", () => {
  const container = makeElement("div");
  const panes = renderLayout(container, nestedTree(), { width: 1000, height: 600 });
  assert.deepStrictEqual([...panes.keys()], ["%1", "%2", "%3"]);
  for (const el of panes.values()) assert.ok(el.classList.contains("pane"));
});

test("renderLayout nests flex containers with flex-grow taken from the ratios", () => {
  const container = makeElement("div");
  renderLayout(container, nestedTree(), { width: 1000, height: 600 });

  const outer = container.children[0];
  assert.strictEqual(outer.style.flexDirection, "row", "sideBySide splits are rows");
  const [first, divider, second] = outer.children;
  assert.strictEqual(first.style.flexGrow, "0.4");
  assert.strictEqual(second.style.flexGrow, "0.6");
  assert.ok(divider.classList.contains("divider"));
  assert.strictEqual(second.style.flexDirection, "column", "stacked splits are columns");
  assert.strictEqual(second.children[0].style.flexGrow, "0.5");
  assert.strictEqual(second.children[2].style.flexGrow, "0.5");
});

test("renderLayout marks the focused pane and replaces prior content", () => {
  const container = makeElement("div");
  renderLayout(container, nestedTree(), { width: 1000, height: 600, focusedPane: "%2" });
  const panes = renderLayout(container, nestedTree(), { width: 1000, height: 600, focusedPane: "%2" });
  assert.strictEqual(container.querySelectorAll(".pane").length, 3, "re-render must replace, not append");
  assert.ok(panes.get("%2").classList.contains("focused"));
  assert.ok(!panes.get("%1").classList.contains("focused"));
});

test("renderLayout in narrow mode renders only the focused leaf, full size", () => {
  const container = makeElement("div");
  const panes = renderLayout(container, nestedTree(), { width: 390, height: 700, focusedPane: "%3" });
  assert.deepStrictEqual([...panes.keys()], ["%3"]);
  assert.strictEqual(container.querySelectorAll(".divider").length, 0, "no dividers when collapsed");
  assert.strictEqual(container.querySelectorAll(".pane").length, 1);
});

test("renderLayout tags every pane element with its pane id and box size", () => {
  const container = makeElement("div");
  const panes = renderLayout(container, nestedTree(), { width: 1004, height: 604 });
  assert.strictEqual(panes.get("%1").dataset.paneId, "%1");
  assert.deepStrictEqual(
    [...panes.values()].map((el) => [Number(el.dataset.width), Number(el.dataset.height)]),
    [[400, 604], [600, 300], [600, 300]]
  );
});

test("clicking a pane reports it to onFocus", () => {
  const container = makeElement("div");
  const focused = [];
  const panes = renderLayout(container, nestedTree(), {
    width: 1000, height: 600, onFocus: (paneId) => focused.push(paneId),
  });
  panes.get("%2").dispatch("pointerdown", { clientX: 700, clientY: 100 });
  assert.deepStrictEqual(focused, ["%2"]);
});

test("dragging a divider adjusts only the local flex-grow and sends nothing", () => {
  const container = makeElement("div");
  const sent = [];
  renderLayout(container, nestedTree(), {
    width: 1000, height: 600, onSend: (msg) => sent.push(msg),
  });
  const outer = container.children[0];
  const [first, divider, second] = outer.children;

  divider.dispatch("pointerdown", { clientX: 400, clientY: 300, pointerId: 1 });
  divider.dispatch("pointermove", { clientX: 600, clientY: 300, pointerId: 1 });
  divider.dispatch("pointerup", { clientX: 600, clientY: 300, pointerId: 1 });

  assert.strictEqual(Number(first.style.flexGrow) + Number(second.style.flexGrow), 1);
  assert.ok(Number(first.style.flexGrow) > 0.4, "dragging right grows the leading pane");
  assert.deepStrictEqual(sent, [], "a remote drag must never restructure the desktop layout");
});

test("a divider drag is clamped so a pane can never collapse to nothing", () => {
  const container = makeElement("div");
  renderLayout(container, nestedTree(), { width: 1000, height: 600 });
  const outer = container.children[0];
  const [first, divider, second] = outer.children;

  divider.dispatch("pointerdown", { clientX: 400, clientY: 300, pointerId: 1 });
  divider.dispatch("pointermove", { clientX: -5000, clientY: 300, pointerId: 1 });

  const grow = Number(first.style.flexGrow);
  assert.ok(grow > 0 && grow < 1, `flex-grow escaped its bounds: ${grow}`);
  assert.ok(Number(second.style.flexGrow) > 0);
});
