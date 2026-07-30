// Unit tests for Resources/remote/layout.js: turning a tab's LayoutNode
// tree into boxes, and rendering those boxes as nested flex containers.
import { test } from "node:test";
import assert from "node:assert/strict";
import { layoutToBoxes, renderLayout, layoutStructure, layoutRatios, applyRatios,
         paneMount, DIVIDER_PX, COLLAPSE_BELOW_PX,
         PANE_HEADER_PX } from "../../Resources/remote/layout.js";
import { createPaneManager } from "../../Resources/remote/panes.js";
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
    width: 800, height: 600, visible: true, header: false,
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

// A pane's header is drawn over the pane's own top padding, and xterm's fit
// addon sizes a terminal from `getComputedStyle(parent).height` — which on a
// `box-sizing: border-box` element is the *border* box, padding included. Fit
// a terminal straight to the padded pane and it asks for one row per 15px of
// a box that is 22px shorter than it measured, so the bottom row and a half
// are painted under the pane's `overflow: hidden`. Hence the inner body: the
// box the terminal mounts into carries no padding of its own.
test("a terminal mounts into the pane's body, never the padded pane itself", () => {
  const container = makeElement("div");
  const panes = renderLayout(container, nestedTree(),
                             { width: 1000, height: 600, headerPx: PANE_HEADER_PX });
  for (const [paneId, el] of panes) {
    assert.ok(el.classList.contains("has-header"), `${paneId} draws a header`);
    const body = paneMount(el);
    assert.notStrictEqual(body, el, `${paneId}: the padded pane is not a mount box`);
    assert.ok(body.classList.contains("pane-body"));
    assert.strictEqual(body.parentNode, el);
    assert.ok(el.children[0].classList.contains("pane-header"),
      "the header stays first: updatePaneHeaders reads children[0]");
  }
});

test("paneMount falls back to the element itself when a pane has no body", () => {
  const bare = makeElement("div");
  assert.strictEqual(paneMount(bare), bare);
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

// A drag resizes the pane boxes and nothing refits the terminals inside them:
// the window `resize` event does not fire for a divider, and the `sessions`
// push whose handler calls fitAll only arrives on the next shell prompt. An
// idle pane would therefore sit at its old cols/rows indefinitely — the box
// moves, the content does not reflow, and the pty is never told.
test("dragging a divider refits the panes it resized", () => {
  const container = makeElement("div");
  const refits = [];
  renderLayout(container, nestedTree(), {
    width: 1000, height: 600, onPaneResize: () => refits.push(1),
  });
  const [, divider] = container.children[0].children;

  divider.dispatch("pointerdown", { clientX: 400, clientY: 300, pointerId: 1 });
  divider.dispatch("pointermove", { clientX: 600, clientY: 300, pointerId: 1 });
  assert.ok(refits.length >= 1, "the drag refits as it moves, so the resize looks live");
  divider.dispatch("pointerup", { clientX: 600, clientY: 300, pointerId: 1 });
  assert.ok(refits.length >= 2, "and once more on release, so the final size always lands");
});

test("a divider with no onPaneResize still drags", () => {
  const container = makeElement("div");
  renderLayout(container, nestedTree(), { width: 1000, height: 600 });
  const [first, divider] = container.children[0].children;
  divider.dispatch("pointerdown", { clientX: 400, clientY: 300, pointerId: 1 });
  divider.dispatch("pointermove", { clientX: 600, clientY: 300, pointerId: 1 });
  divider.dispatch("pointerup", { clientX: 600, clientY: 300, pointerId: 1 });
  assert.ok(Number(first.style.flexGrow) > 0.4);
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

// --- ratio changes without a remount ---------------------------------------
//
// `sessions` is re-broadcast on every title and pwd change — essentially
// every shell prompt — and carries `ratio` as a full-precision Double taken
// from the desktop's live divider position. app.js keys its remount decision
// on `layoutStructure` (no ratios) and re-apportions the mounted elements
// with `applyRatios` instead, because remounting disposes, re-attaches and
// replays up to 5000 lines per pane.

/** app.js's mount pipeline, so these tests exercise the real thing. */
function mountTabWithTerminals(container, node, opts) {
  const sent = [];
  const terminals = [];
  const manager = createPaneManager({
    client: { send: (msg) => sent.push(msg), sendBinary: () => {} },
    createTerminal: ({ paneId, element }) => {
      const term = { paneId, element, disposed: false,
                     write: () => {}, dispose: () => { term.disposed = true; } };
      terminals.push(term);
      return term;
    },
  });
  const elements = renderLayout(container, node, opts);
  manager.show([...elements].map(([paneId, element]) => ({
    paneId, element: paneMount(element),
    cols: Math.max(2, Math.floor(Number(element.dataset.width) / 9)),
    rows: Math.max(2, Math.floor(Number(element.dataset.height) / 18)),
  })));
  return { manager, elements, terminals, sent };
}

test("a ratio-only change leaves the remount signature identical", () => {
  const moved = nestedTree();
  moved.split.ratio = 0.6183746251;
  assert.deepStrictEqual(layoutStructure(moved), layoutStructure(nestedTree()),
    "only `ratio` differs, so the DOM structure must compare equal");
  assert.notDeepStrictEqual(layoutRatios(moved), layoutRatios(nestedTree()));
});

test("layoutRatios ignores jitter below the precision the DOM renders at", () => {
  const jittered = nestedTree();
  jittered.split.ratio = 0.4 + 1e-9;
  assert.deepStrictEqual(layoutRatios(jittered), layoutRatios(nestedTree()),
    "a ratio that renders to the same flex value must not count as a change — "
    + "otherwise a divider the user dragged is snapped back on every prompt");
});

test("a ratio-only sessions push re-apportions in place: no remount, no replay", () => {
  const container = makeElement("div");
  const opts = { width: 1004, height: 604, focusedPane: "%1" };
  const { manager, elements, terminals, sent } =
    mountTabWithTerminals(container, nestedTree(), opts);
  const identities = new Map(elements);
  const streams = manager.panes().map((p) => [p.paneId, p.streamId]);
  sent.length = 0;

  const moved = nestedTree();
  moved.split.ratio = 0.62;
  applyRatios(container, moved, opts);

  // Same elements, same terminals, same streams: nothing was torn down.
  for (const [paneId, el] of identities) {
    assert.ok(el === elements.get(paneId), `${paneId} was remounted into a new element`);
  }
  assert.strictEqual(container.querySelectorAll(".pane").length, 3);
  assert.deepStrictEqual(terminals.filter((t) => t.disposed), []);
  assert.deepStrictEqual(sent, [], "no detach, no attach — and so no replay");
  assert.deepStrictEqual(manager.panes().map((p) => [p.paneId, p.streamId]), streams);

  // ...and the split really did move.
  const [first, , second] = container.children[0].children;
  assert.strictEqual(first.style.flexGrow, "0.62");
  assert.strictEqual(second.style.flexGrow, "0.38");
  assert.strictEqual(Number(first.dataset.width), 620,
    "the leaf's recorded box size follows the new ratio");
});

test("applyRatios walks a nested split and skips collapsed branches", () => {
  const container = makeElement("div");
  renderLayout(container, nestedTree(), { width: 1004, height: 604 });
  const moved = nestedTree();
  moved.split.second.split.ratio = 0.25;
  applyRatios(container, moved, { width: 1004, height: 604 });
  const inner = container.children[0].children[2];
  assert.strictEqual(inner.children[0].style.flexGrow, "0.25");
  assert.strictEqual(inner.children[2].style.flexGrow, "0.75");

  // Narrow mode renders one leaf with no split wrappers at all; applying a
  // ratio to that must be a well-behaved no-op, not a crash.
  const narrow = makeElement("div");
  const panes = renderLayout(narrow, nestedTree(), { width: 390, height: 700, focusedPane: "%3" });
  applyRatios(narrow, moved, { width: 390, height: 700, focusedPane: "%3" });
  assert.strictEqual(panes.get("%3").dataset.width, "390");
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

// --- pane headers ----------------------------------------------------------
//
// The desktop draws a title strip above each pane of a split tab
// (PaneTitleBar) and none at all on an unsplit one. The browser mirrored
// neither, so a split tab was two anonymous terminals side by side. The
// header occupies real height, so it has to come out of the box the
// terminal is sized from — otherwise every pane in a split tab is estimated
// one row too tall.

test("PANE_HEADER_PX is a positive height the caller can reserve", () => {
  assert.ok(PANE_HEADER_PX > 0);
});

test("headers are off by default, so a caller that asks for nothing gets today's boxes", () => {
  const boxes = layoutToBoxes(nestedTree(), { width: 1004, height: 604 });
  assert.deepStrictEqual(boxes.map((b) => b.header), [false, false, false]);
  assert.deepStrictEqual(boxes.map((b) => b.height), [604, 300, 300]);
});

test("a multi-pane tab takes the header height out of every box", () => {
  const bare = layoutToBoxes(nestedTree(), { width: 1004, height: 604 });
  const boxes = layoutToBoxes(nestedTree(), { width: 1004, height: 604, headerPx: 20 });
  assert.deepStrictEqual(boxes.map((b) => b.header), [true, true, true]);
  assert.deepStrictEqual(
    boxes.map((b) => b.height), bare.map((b) => b.height - 20),
    "the terminal gets the box minus its header");
  assert.deepStrictEqual(boxes.map((b) => b.width), bare.map((b) => b.width),
    "a header is full width; it costs no columns");
});

test("a single-pane tab gets no header, exactly like the desktop", () => {
  const boxes = layoutToBoxes({ leaf: { pane: "%9" } }, { width: 800, height: 600, headerPx: 20 });
  assert.deepStrictEqual(boxes.map((b) => b.header), [false]);
  assert.strictEqual(boxes[0].height, 600, "no header means no height taken");
});

test("collapsed to one pane there is no header: the pane switcher already names it", () => {
  const boxes = layoutToBoxes(nestedTree(), { width: 390, height: 700, focusedPane: "%2", headerPx: 20 });
  assert.deepStrictEqual(boxes.map((b) => b.header), [false, false, false]);
  const shown = boxes.find((b) => b.visible);
  assert.strictEqual(shown.height, 700, "a phone must not lose 20px to a redundant strip");
});

test("renderLayout draws one header per pane, titled, when the tab is split", () => {
  const container = makeElement("div");
  const titles = { "%1": "job-costing", "%2": "job-costing", "%3": "logs" };
  const panes = renderLayout(container, nestedTree(), {
    width: 1004, height: 604, headerPx: 20, focusedPane: "%2",
    paneTitle: (paneId) => titles[paneId],
  });
  const headers = container.querySelectorAll(".pane-header");
  assert.strictEqual(headers.length, 3, "one header per pane");
  assert.deepStrictEqual(headers.map((h) => h.textContent),
    ["job-costing", "job-costing", "logs"]);
  for (const [paneId, el] of panes) {
    assert.ok(el.classList.contains("has-header"), `${paneId} must reserve header space`);
    assert.ok(el.querySelector(".pane-header"), `${paneId} has no header`);
    assert.ok(el.querySelector(".pane-dot"), `${paneId} has no status dot`);
  }
});

test("exactly one pane is marked focused, and it is the one carrying the header tint", () => {
  const container = makeElement("div");
  renderLayout(container, nestedTree(), {
    width: 1004, height: 604, headerPx: 20, focusedPane: "%2",
    paneTitle: (paneId) => paneId,
  });
  const focused = container.querySelectorAll(".pane").filter((p) => p.classList.contains("focused"));
  assert.strictEqual(focused.length, 1);
  assert.strictEqual(focused[0].dataset.paneId, "%2");
  // The distinction is drawn by `.pane.focused .pane-header` in index.html;
  // what this file can pin is that the header is inside the marked pane, so
  // that rule has something to select.
  assert.ok(focused[0].querySelector(".pane-header"));
});

test("a one-pane tab renders no header element at all", () => {
  const container = makeElement("div");
  renderLayout(container, { leaf: { pane: "%9" } }, {
    width: 800, height: 600, headerPx: 20, paneTitle: () => "shell",
  });
  assert.deepStrictEqual(container.querySelectorAll(".pane-header"), []);
  assert.strictEqual(container.querySelector(".pane").classList.contains("has-header"), false);
});

test("the pane element's box size is the header-adjusted one", () => {
  const container = makeElement("div");
  const panes = renderLayout(container, nestedTree(), {
    width: 1004, height: 604, headerPx: 20, paneTitle: (p) => p,
  });
  assert.deepStrictEqual(
    [...panes.values()].map((el) => [Number(el.dataset.width), Number(el.dataset.height)]),
    [[400, 584], [600, 280], [600, 280]]);
});

test("applyRatios keeps the header out of the box size too", () => {
  const container = makeElement("div");
  const panes = renderLayout(container, nestedTree(), {
    width: 1004, height: 604, headerPx: 20, paneTitle: (p) => p,
  });
  const moved = nestedTree();
  moved.split.second.split.ratio = 0.25;
  applyRatios(container, moved, { width: 1004, height: 604, headerPx: 20 });
  assert.strictEqual(Number(panes.get("%2").dataset.height), 150 - 20);
  assert.strictEqual(Number(panes.get("%3").dataset.height), 450 - 20);
});

test("the header dot takes the tab's accent colour when the tab has one", () => {
  const container = makeElement("div");
  renderLayout(container, nestedTree(), {
    width: 1004, height: 604, headerPx: 20, paneTitle: (p) => p, dotColor: "#30B0C7",
  });
  for (const dot of container.querySelectorAll(".pane-dot")) {
    assert.strictEqual(dot.style.background, "#30B0C7");
  }
});

test("a missing paneTitle falls back to something, and never throws", () => {
  const container = makeElement("div");
  renderLayout(container, nestedTree(), { width: 1004, height: 604, headerPx: 20 });
  for (const header of container.querySelectorAll(".pane-header")) {
    assert.strictEqual(typeof header.textContent, "string");
    assert.ok(header.textContent.length > 0);
  }
});
