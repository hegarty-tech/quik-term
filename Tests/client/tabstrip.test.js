// Unit tests for Resources/remote/tabstrip.js.
//
// These pin the defect this work fixes: the old strip rendered one button
// per *pane*, labelled `Job Costing·%1`, so five tabs became eleven
// identical grey buttons. One button per tab, real titles, colour accents.
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  buildTabModel, renderTabStrip, TAB_COLORS, tabColorHex,
  stripPlacement, applyStripPlacement, STRIP_COLLAPSE_BELOW_PX,
} from "../../Resources/remote/tabstrip.js";
import { COLLAPSE_BELOW_PX } from "../../Resources/remote/layout.js";
import { makeElement } from "./fakedom.js";

/** Two tabs; the first is split across two panes, the second is not. */
function sessions() {
  return {
    tabs: [
      {
        id: "tab-1", title: "Job Costing", color: "teal",
        layout: { split: { sideBySide: true, ratio: 0.5,
                           first: { leaf: { pane: "%1" } },
                           second: { leaf: { pane: "%2" } } } },
        panes: [
          { id: "%1", title: "%1", pwd: "/a", busy: false, focused: true },
          { id: "%2", title: "%2", pwd: "/b", busy: false, focused: false },
        ],
      },
      {
        id: "tab-2", title: "Notes", color: null, layout: { leaf: { pane: "%3" } },
        panes: [{ id: "%3", title: "%3", pwd: "/c", busy: false, focused: false }],
      },
    ],
  };
}

test("buildTabModel returns one entry per tab, not per pane", () => {
  const model = buildTabModel(sessions());
  assert.strictEqual(model.length, 2);
  assert.deepStrictEqual(model.map((t) => t.id), ["tab-1", "tab-2"]);
});

test("a multi-pane tab reports its pane count", () => {
  const model = buildTabModel(sessions());
  assert.strictEqual(model[0].paneCount, 2);
  assert.strictEqual(model[1].paneCount, 1);
});

test("labels are tab titles and never contain a raw %N pane id", () => {
  const model = buildTabModel(sessions());
  assert.deepStrictEqual(model.map((t) => t.label), ["Job Costing", "Notes"]);
  for (const tab of model) assert.ok(!tab.label.includes("%"), `label leaked an id: ${tab.label}`);
});

test("a blank or id-shaped tab title falls back to a positional label", () => {
  const model = buildTabModel({
    tabs: [
      { id: "t1", title: "", panes: [] },
      { id: "t2", title: "   ", panes: [] },
      { id: "t3", title: "%7", panes: [] },
    ],
  });
  assert.deepStrictEqual(model.map((t) => t.label), ["Tab 1", "Tab 2", "Tab 3"]);
  for (const tab of model) assert.ok(!tab.label.includes("%"));
});

test("tab colours map to the macOS system palette", () => {
  assert.deepStrictEqual(TAB_COLORS, {
    red: "#FF3B30", orange: "#FF9500", yellow: "#FFCC00", green: "#34C759",
    teal: "#30B0C7", blue: "#007AFF", purple: "#AF52DE", pink: "#FF2D55",
  });
  assert.strictEqual(tabColorHex("teal"), "#30B0C7");
  assert.strictEqual(tabColorHex("chartreuse"), null);
  assert.strictEqual(tabColorHex(null), null);

  const model = buildTabModel(sessions());
  assert.strictEqual(model[0].colorHex, "#30B0C7");
  assert.strictEqual(model[1].colorHex, null);
});

test("the active tab is the one holding the focused pane when none is named", () => {
  const model = buildTabModel(sessions());
  assert.deepStrictEqual(model.map((t) => t.active), [true, false]);
});

test("an explicit active tab id overrides desktop focus", () => {
  const model = buildTabModel(sessions(), "tab-2");
  assert.deepStrictEqual(model.map((t) => t.active), [false, true]);
});

test("buildTabModel accepts a bare tab array and an empty model", () => {
  assert.strictEqual(buildTabModel(sessions().tabs).length, 2);
  assert.deepStrictEqual(buildTabModel(null), []);
  assert.deepStrictEqual(buildTabModel({}), []);
});

test("buildTabModel carries the panes and layout through for the caller", () => {
  const model = buildTabModel(sessions());
  assert.deepStrictEqual(model[0].panes.map((p) => p.id), ["%1", "%2"]);
  assert.deepStrictEqual(model[0].layout, sessions().tabs[0].layout);
});

test("renderTabStrip draws one tab button per tab plus a new-tab button", () => {
  const bar = makeElement("div");
  renderTabStrip(bar, buildTabModel(sessions()), {});
  const tabs = bar.querySelectorAll(".tab");
  assert.strictEqual(tabs.length, 2, "one button per tab, not per pane");
  assert.strictEqual(bar.querySelectorAll(".tab-new").length, 1);
  for (const button of tabs) assert.ok(!button.textContent.includes("%"));
  assert.ok(tabs[0].textContent.includes("Job Costing"));
  assert.ok(tabs[1].textContent.includes("Notes"));
});

test("renderTabStrip marks the active tab and draws a colour bar only when set", () => {
  const bar = makeElement("div");
  renderTabStrip(bar, buildTabModel(sessions()), {});
  const [first, second] = bar.querySelectorAll(".tab");
  assert.ok(first.classList.contains("active"));
  assert.ok(!second.classList.contains("active"));

  const bars = bar.querySelectorAll(".tab-color");
  assert.strictEqual(bars.length, 1);
  assert.strictEqual(bars[0].style.background, "#30B0C7");
});

test("renderTabStrip shows a pane count badge only for split tabs", () => {
  const bar = makeElement("div");
  renderTabStrip(bar, buildTabModel(sessions()), {});
  const [first, second] = bar.querySelectorAll(".tab");
  assert.deepStrictEqual(first.querySelectorAll(".tab-panes").map((b) => b.textContent), ["2"]);
  assert.deepStrictEqual(second.querySelectorAll(".tab-panes"), []);
});

test("renderTabStrip replaces previous content instead of appending", () => {
  const bar = makeElement("div");
  const model = buildTabModel(sessions());
  renderTabStrip(bar, model, {});
  renderTabStrip(bar, model, {});
  assert.strictEqual(bar.querySelectorAll(".tab").length, 2);
});

test("clicking a tab selects it; clicking × closes it without also selecting", () => {
  const bar = makeElement("div");
  const selected = [];
  const closed = [];
  renderTabStrip(bar, buildTabModel(sessions()), {
    onSelect: (id) => selected.push(id),
    onClose: (id) => closed.push(id),
  });
  const [first, second] = bar.querySelectorAll(".tab");
  second.click();
  assert.deepStrictEqual(selected, ["tab-2"]);

  const event = first.querySelector(".close").click();
  assert.deepStrictEqual(closed, ["tab-1"]);
  assert.ok(event.stopped, "× must stop propagation so the tab is not also selected");
  assert.deepStrictEqual(selected, ["tab-2"], "closing must not select");
});

test("the new-tab button calls onNew", () => {
  const bar = makeElement("div");
  let created = 0;
  renderTabStrip(bar, buildTabModel(sessions()), { onNew: () => { created += 1; } });
  bar.querySelector(".tab-new").click();
  assert.strictEqual(created, 1);
});

test("renderTabStrip works with no handlers supplied", () => {
  const bar = makeElement("div");
  renderTabStrip(bar, buildTabModel(sessions()));
  bar.querySelectorAll(".tab")[0].click();
  bar.querySelector(".close").click();
  bar.querySelector(".tab-new").click();
});

// --- strip orientation -----------------------------------------------------
//
// The desktop's tab strip sits opposite the edge QuikTerm slides in from
// (`edge` in the app's settings, echoed on the `sessions` message), so a
// user running `edge = "right"` has a vertical strip down the left of the
// window. The browser drew a horizontal strip along the top no matter what,
// which is the mismatch this fixes.

test("a left/right edge puts the strip vertically on the opposite side", () => {
  assert.deepStrictEqual(stripPlacement("right", { width: 1200 }), { side: "left", vertical: true });
  assert.deepStrictEqual(stripPlacement("left", { width: 1200 }), { side: "right", vertical: true });
});

test("a top/bottom edge keeps a horizontal strip, on the opposite side", () => {
  assert.deepStrictEqual(stripPlacement("top", { width: 1200 }), { side: "bottom", vertical: false });
  assert.deepStrictEqual(stripPlacement("bottom", { width: 1200 }), { side: "top", vertical: false });
});

test("a missing or unknown edge falls back to today's horizontal strip on top", () => {
  for (const edge of [undefined, null, "", "sideways", 7]) {
    assert.deepStrictEqual(stripPlacement(edge, { width: 1200 }),
      { side: "top", vertical: false }, JSON.stringify(edge));
  }
});

test("below the breakpoint a vertical strip falls back to horizontal", () => {
  // A vertical strip on a phone eats the width that actually matters.
  assert.deepStrictEqual(stripPlacement("right", { width: 390 }), { side: "top", vertical: false });
  assert.deepStrictEqual(stripPlacement("left", { width: 699 }), { side: "top", vertical: false });
  assert.deepStrictEqual(stripPlacement("right", { width: STRIP_COLLAPSE_BELOW_PX }),
    { side: "left", vertical: true }, "the breakpoint itself is still wide");
});

test("a narrow viewport leaves an already-horizontal strip where it was", () => {
  assert.deepStrictEqual(stripPlacement("top", { width: 390 }), { side: "bottom", vertical: false });
});

test("an unknown width does not force the narrow fallback", () => {
  assert.deepStrictEqual(stripPlacement("right", {}), { side: "left", vertical: true });
  assert.deepStrictEqual(stripPlacement("right", { width: 0 }), { side: "left", vertical: true });
});

test("the strip breakpoint is the same 700px the layout collapses at", () => {
  assert.strictEqual(STRIP_COLLAPSE_BELOW_PX, COLLAPSE_BELOW_PX);
  assert.deepStrictEqual(stripPlacement("right", { width: 500, collapseBelow: 400 }),
    { side: "left", vertical: true }, "overridable for tests");
});

test("applyStripPlacement flips the app's flex direction and the strip's own axis", () => {
  const app = makeElement("div");
  const strip = makeElement("div");

  applyStripPlacement(app, strip, stripPlacement("right", { width: 1200 }));
  assert.ok(app.classList.contains("strip-left"));
  assert.ok(strip.classList.contains("vertical"));

  // Re-applying must not leave the previous side's class behind, or the two
  // rules fight and the strip lands wherever the stylesheet order decides.
  applyStripPlacement(app, strip, stripPlacement("top", { width: 1200 }));
  assert.ok(app.classList.contains("strip-bottom"));
  assert.ok(!app.classList.contains("strip-left"));
  assert.ok(!strip.classList.contains("vertical"));
});

test("applyStripPlacement leaves unrelated classes on the app element alone", () => {
  const app = makeElement("div");
  app.className = "booted strip-top";
  applyStripPlacement(app, makeElement("div"), stripPlacement("left", { width: 1200 }));
  assert.ok(app.classList.contains("booted"));
  assert.ok(app.classList.contains("strip-right"));
  assert.ok(!app.classList.contains("strip-top"));
});

test("a vertical strip still renders label, colour bar, pane count and close, in that order", () => {
  // The vertical presentation (rotated label, accent on the outer edge,
  // close button under the label) is CSS on `#tabs.vertical`, so the DOM is
  // the same one the horizontal strip uses — which is what lets the two
  // share every handler and every test above this one.
  const bar = makeElement("div");
  applyStripPlacement(makeElement("div"), bar, stripPlacement("right", { width: 1200 }));
  renderTabStrip(bar, buildTabModel(sessions()), {});
  const [first] = bar.querySelectorAll(".tab");
  assert.deepStrictEqual(first.children.map((c) => c.className),
    ["tab-color", "tab-label", "tab-panes", "close"]);
  assert.strictEqual(first.querySelector(".tab-label").textContent, "Job Costing");
});
