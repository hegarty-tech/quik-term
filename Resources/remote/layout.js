// Renders a tab's split-pane tree, mirroring the desktop layout.
//
// The tree arrives as `TabInfo.layout` (`LayoutNode` in
// Sources/QuikTermControl/ControlProtocol.swift), encoded as an explicit
// single-key container so this file can parse it by hand:
//
//   {"leaf":  {"pane": "%3"}}
//   {"split": {"sideBySide": true, "ratio": 0.4, "first": …, "second": …}}
//
// `ratio` is the leading child's share of the split, 0-1.
//
// Wide viewports render nested flexboxes with a draggable 4px divider
// between siblings. A drag adjusts local `flex-grow` only and sends
// nothing: the remote client never restructures the desktop layout.
// Below `COLLAPSE_BELOW_PX` the tree collapses to the focused leaf alone —
// but `layoutToBoxes` still returns every pane, so the caller can draw a
// pane switcher for the ones it isn't showing.
"use strict";

/** Divider thickness in px; also subtracted when sizing a split's children. */
export const DIVIDER_PX = 4;

/** Viewport width below which the tree collapses to a single pane. */
export const COLLAPSE_BELOW_PX = 700;

/**
 * Height of a pane's title strip, mirroring the desktop's `PaneTitleBar`.
 * Headers are drawn *inside* the pane box, so this comes out of the height
 * the terminal is sized from — otherwise every pane in a split tab is
 * estimated one row too tall.
 */
export const PANE_HEADER_PX = 22;

/** Smallest share a pane may be dragged down to, so it can never vanish. */
const MIN_RATIO = 0.05;

function clampRatio(value) {
  const ratio = typeof value === "number" && Number.isFinite(value) ? value : 0.5;
  return Math.min(1 - MIN_RATIO, Math.max(MIN_RATIO, ratio));
}

/** Trims float noise so `1 - 0.3` doesn't reach CSS as "0.7000000000000001". */
function flexValue(ratio) {
  return String(Math.round(ratio * 10000) / 10000);
}

/** Splits `size` px between two children, reserving the divider. */
function splitSizes(size, ratio) {
  const usable = Math.max(0, size - DIVIDER_PX);
  const first = Math.round(usable * ratio);
  return [first, usable - first];
}

function asLeaf(node) {
  return node && node.leaf && typeof node.leaf.pane === "string" ? node.leaf.pane : null;
}

function asSplit(node) {
  if (!node || !node.split) return null;
  const split = node.split;
  return {
    sideBySide: split.sideBySide !== false,
    ratio: clampRatio(split.ratio),
    first: split.first,
    second: split.second,
  };
}

/**
 * Flattens a layout tree into a DOM-free list of boxes, in visual order
 * (leading child first, depth first).
 *
 * @param {?object} node - a `LayoutNode` as it comes off the wire.
 * @param {{width?: number, height?: number, collapseBelow?: number,
 *   focusedPane?: ?string, headerPx?: number}} [opts] - viewport size in CSS
 *   px, the pane the client considers focused (which decides what survives
 *   the collapse), and the height to reserve for a pane header (0 = none).
 * @returns {Array<{paneId: string, flexPath: number[], sideBySide: boolean,
 *   ratio: number, width: number, height: number, visible: boolean,
 *   header: boolean}>}
 *   `flexPath` is the child-index path from the root (`[]` for a lone leaf,
 *   `[1, 0]` for the leading child of the trailing split). `ratio` and
 *   `sideBySide` describe the box's own share of, and orientation within,
 *   its parent split. `height` is what the *terminal* gets: `headerPx` has
 *   already been taken out of it where `header` is true.
 */
export function layoutToBoxes(node, opts = {}) {
  const width = opts.width || 0;
  const height = opts.height || 0;
  const collapseBelow = opts.collapseBelow ?? COLLAPSE_BELOW_PX;
  const headerPx = opts.headerPx || 0;
  const boxes = [];

  (function walk(current, box, path, sideBySide, ratio) {
    const paneId = asLeaf(current);
    if (paneId !== null) {
      boxes.push({
        paneId, flexPath: path, sideBySide, ratio,
        width: box.width, height: box.height, visible: true, header: false,
      });
      return;
    }
    const split = asSplit(current);
    if (!split) return; // unknown node shape: render nothing rather than throw
    const [firstPx, secondPx] = splitSizes(
      split.sideBySide ? box.width : box.height, split.ratio);
    const firstBox = split.sideBySide
      ? { width: firstPx, height: box.height } : { width: box.width, height: firstPx };
    const secondBox = split.sideBySide
      ? { width: secondPx, height: box.height } : { width: box.width, height: secondPx };
    walk(split.first, firstBox, [...path, 0], split.sideBySide, split.ratio);
    walk(split.second, secondBox, [...path, 1], split.sideBySide, 1 - split.ratio);
  })(node, { width, height }, [], true, 1);

  if (width > 0 && width < collapseBelow && boxes.length > 0) {
    // Collapsed: one pane fills the viewport, the rest stay in the list so
    // the caller can offer them in a switcher.
    let shown = boxes.find((b) => b.paneId === opts.focusedPane) || boxes[0];
    for (const box of boxes) box.visible = box === shown;
    shown.width = width;
    shown.height = height;
  }

  // A header goes on every pane of a split tab and on none of an unsplit
  // one, exactly like the desktop. Keying that off the number of *visible*
  // panes is one rule that gets both cases right, and also gets the
  // collapsed phone view right for free: only one pane is on screen there,
  // and the pane switcher above it already names every pane, so a header
  // would be a redundant strip on the device with the least room for one.
  const visible = boxes.filter((box) => box.visible);
  if (headerPx > 0 && visible.length > 1) {
    for (const box of visible) {
      box.header = true;
      box.height = Math.max(0, box.height - headerPx);
    }
  }
  return boxes;
}

/**
 * The part of a layout tree that decides the *DOM*: which panes, nested how,
 * in what orientation. `ratio` is deliberately dropped.
 *
 * `ratio` reaches us as a full-precision Double computed from the desktop's
 * live divider position, and `sessions` is re-broadcast on every title and
 * pwd change — i.e. on essentially every shell prompt. Keeping it in the
 * caller's remount signature meant that after anything nudged the desktop
 * layout, the next prompt rebuilt the whole DOM, and every pane was disposed,
 * re-attached and replayed (up to 5000 lines each). Ratio changes are applied
 * to the existing elements by `applyRatios` instead.
 *
 * @param {?object} node - a `LayoutNode`.
 * @returns {?object} a JSON-stringifiable structure with no ratios in it.
 */
export function layoutStructure(node) {
  const paneId = asLeaf(node);
  if (paneId !== null) return { pane: paneId };
  const split = asSplit(node);
  if (!split) return null;
  return {
    sideBySide: split.sideBySide,
    first: layoutStructure(split.first),
    second: layoutStructure(split.second),
  };
}

/**
 * Every split's ratio, depth first, quantized to the precision `flexValue`
 * renders at. Two trees with equal `layoutRatios` produce byte-identical
 * flex values, so the caller can skip `applyRatios` entirely — which is what
 * lets a divider the user dragged survive the next `sessions` push.
 *
 * @param {?object} node - a `LayoutNode`.
 * @returns {number[]}
 */
export function layoutRatios(node) {
  const out = [];
  (function walk(current) {
    const split = asSplit(current);
    if (!split) return;
    out.push(Math.round(split.ratio * 10000) / 10000);
    walk(split.first);
    walk(split.second);
  })(node);
  return out;
}

function hasVisibleLeaf(node, visible) {
  const paneId = asLeaf(node);
  if (paneId !== null) return visible.has(paneId);
  const split = asSplit(node);
  if (!split) return false;
  return hasVisibleLeaf(split.first, visible) || hasVisibleLeaf(split.second, visible);
}

/**
 * Re-apportions an already-rendered tree in place: same elements, same
 * terminals, new flex values. Safe to call only when `node` has the same
 * `layoutStructure` as the tree the DOM was rendered from — the walk assumes
 * the DOM mirrors the tree and bails out where it doesn't.
 *
 * @param {HTMLElement} container - the same container `renderLayout` filled.
 * @param {?object} node - a `LayoutNode` differing only in its ratios.
 * @param {{width?: number, height?: number, collapseBelow?: number,
 *   focusedPane?: ?string}} [opts] - as `renderLayout`.
 */
export function applyRatios(container, node, opts = {}) {
  const width = opts.width ?? container.clientWidth ?? 0;
  const height = opts.height ?? container.clientHeight ?? 0;
  const boxes = layoutToBoxes(node, { ...opts, width, height });
  const visible = new Map(boxes.filter((b) => b.visible).map((b) => [b.paneId, b]));

  (function apply(current, el) {
    if (!el) return;
    const paneId = asLeaf(current);
    if (paneId !== null) {
      const box = visible.get(paneId);
      if (!box) return;
      // Kept honest for anything reading the box size back off the DOM; the
      // terminals themselves refit from their real geometry.
      el.dataset.width = String(box.width);
      el.dataset.height = String(box.height);
      return;
    }
    const split = asSplit(current);
    if (!split) return;
    // Narrow mode renders a split with one surviving child as that child —
    // no wrapper, no divider — so descend without consuming an element.
    if (!hasVisibleLeaf(split.first, visible)) return apply(split.second, el);
    if (!hasVisibleLeaf(split.second, visible)) return apply(split.first, el);
    const firstEl = el.children[0];
    const secondEl = el.children[2]; // [first, divider, second]
    if (!firstEl || !secondEl) return; // DOM out of step: leave it to a remount
    setFlex(firstEl, split.ratio);
    setFlex(secondEl, 1 - split.ratio);
    apply(split.first, firstEl);
    apply(split.second, secondEl);
  })(node, container.children ? container.children[0] : null);
}

/**
 * The pane's title strip: a small accent dot and the pane title, mirroring
 * the desktop's `PaneTitleBar`. Absolutely positioned over the pane's own
 * top padding (see `.pane.has-header` in index.html) rather than laid out as
 * a flex sibling, so the divider drag maths and `layoutToBoxes` keep working
 * on one box per pane. The terminal goes in `.pane-body` inside that padding
 * — see `paneMount`.
 */
function makeHeaderElement(doc, box, opts) {
  const header = doc.createElement("div");
  header.className = "pane-header";

  const dot = doc.createElement("span");
  dot.className = "pane-dot";
  // Per pane, like `paneTitle`: panes are coloured individually on the
  // desktop, so one colour for the whole tab would flatten a split's headers
  // to a single shade. A plain string is still accepted.
  const color = typeof opts.dotColor === "function"
    ? opts.dotColor(box.paneId)
    : opts.dotColor;
  if (color) dot.style.background = color;
  header.appendChild(dot);

  const title = doc.createElement("span");
  title.className = "pane-title";
  title.textContent = (opts.paneTitle && opts.paneTitle(box.paneId)) || box.paneId;
  header.appendChild(title);
  header.title = title.textContent;
  return header;
}

/**
 * The box inside a pane that a terminal is opened into — never the pane
 * element itself.
 *
 * A headered pane reserves its title strip as its own `padding-top`, and
 * xterm's fit addon sizes a terminal from
 * `getComputedStyle(terminal.element.parentElement).height`. On a
 * `box-sizing: border-box` element that resolves to the *border* box, padding
 * included, so fitting straight to the pane asks for a terminal 22px taller
 * than the space it has: the bottom row and a half get painted under the
 * pane's `overflow: hidden`, and the pty is told a row count the viewer can't
 * see. `.pane-body` has no padding of its own, so its border box and its
 * content box are the same height and the fit is honest.
 *
 * @param {HTMLElement} el - a pane element from `renderLayout`.
 * @returns {HTMLElement} its body, or `el` itself if it has none.
 */
export function paneMount(el) {
  const body = el && el.querySelector ? el.querySelector(".pane-body") : null;
  return body || el;
}

function makeLeafElement(doc, box, opts) {
  const el = doc.createElement("div");
  el.className = box.paneId === opts.focusedPane ? "pane focused" : "pane";
  if (box.header) el.classList.add("has-header");
  el.dataset.paneId = box.paneId;
  el.dataset.width = String(box.width);
  el.dataset.height = String(box.height);
  el.style.minWidth = "0";
  el.style.minHeight = "0";
  el.style.position = "relative";
  // Header first: updatePaneHeaders in app.js reads it as `children[0]`.
  if (box.header) el.appendChild(makeHeaderElement(doc, box, opts));
  const body = doc.createElement("div");
  body.className = "pane-body";
  el.appendChild(body);
  if (opts.onFocus) {
    // pointerdown, not click: the terminal underneath swallows clicks, and
    // focus should follow the first touch anyway.
    el.addEventListener("pointerdown", () => opts.onFocus(box.paneId));
  }
  return el;
}

function setFlex(el, ratio) {
  el.style.flexGrow = flexValue(ratio);
  el.style.flexShrink = "1";
  el.style.flexBasis = "0";
}

/**
 * Wires a divider so dragging it re-apportions its two siblings' flex-grow.
 * No *layout* is sent to the server: `extentPx` is the parent split's own
 * pixel extent along the drag axis, so a delta converts straight to a ratio,
 * and the desktop's own divider stays where the user left it.
 *
 * `onPaneResize` refits the terminals to their new boxes. Without it the
 * boxes move and the content does not: a divider fires no window `resize`,
 * and the `sessions` push whose handler calls fitAll only arrives on the next
 * shell prompt, so an idle pane keeps its old cols/rows — and the pty keeps
 * the old grid — until something unrelated happens to nudge it.
 *
 * Throttled to one refit per frame while dragging, because fitting reads
 * computed styles and so forces layout, and a pointer can deliver several
 * moves per frame. The release refits synchronously: that one is the size
 * that has to stick, and it must not be dropped by an in-flight frame.
 */
function wireDivider(divider, firstEl, secondEl, sideBySide, extentPx, onPaneResize) {
  let drag = null;
  let queued = false;
  const axis = (event) => (sideBySide ? event.clientX : event.clientY);
  // Absent in the test DOM, where refitting straight away is what we want.
  const view = divider.ownerDocument?.defaultView;
  const schedule = view?.requestAnimationFrame
    ? (fn) => view.requestAnimationFrame(fn)
    : (fn) => fn();

  const refit = (immediate) => {
    if (!onPaneResize) return;
    if (immediate) return void onPaneResize();
    if (queued) return;
    queued = true;
    schedule(() => { queued = false; onPaneResize(); });
  };

  divider.addEventListener("pointerdown", (event) => {
    drag = { origin: axis(event), ratio: Number(firstEl.style.flexGrow) };
    if (divider.setPointerCapture && event.pointerId != null) {
      divider.setPointerCapture(event.pointerId);
    }
    if (event.preventDefault) event.preventDefault();
  });
  divider.addEventListener("pointermove", (event) => {
    if (!drag || extentPx <= 0) return;
    const ratio = clampRatio(drag.ratio + (axis(event) - drag.origin) / extentPx);
    setFlex(firstEl, ratio);
    setFlex(secondEl, 1 - ratio);
    refit(false);
  });
  const end = () => {
    if (!drag) return; // a stray pointerup the divider never owned
    drag = null;
    refit(true);
  };
  divider.addEventListener("pointerup", end);
  divider.addEventListener("pointercancel", end);
}

/**
 * Renders `node` into `container` as nested flex containers, replacing
 * whatever was there.
 *
 * @param {HTMLElement} container
 * @param {?object} node - a `LayoutNode`.
 * @param {{width?: number, height?: number, collapseBelow?: number,
 *   focusedPane?: ?string, onFocus?: (paneId: string) => void,
 *   onPaneResize?: () => void, headerPx?: number,
 *   paneTitle?: (paneId: string) => string,
 *   dotColor?: (?string|function(string): ?string)}} [opts] - omit `width`/`height` to measure
 *   `container` itself. `headerPx` turns pane headers on (see
 *   `PANE_HEADER_PX`); `paneTitle` supplies each one's text and `dotColor`
 *   its accent, per pane id (a bare string colours them all alike).
 *   `onPaneResize` fires while a divider is dragged and once on release, and
 *   is what refits the terminals to their new boxes.
 * @returns {Map<string, HTMLElement>} the element hosting each *visible*
 *   leaf, keyed by pane id, in visual order. Callers mount one terminal per
 *   entry; `dataset.width`/`dataset.height` carry the box's pixel size, with
 *   any header already deducted.
 */
export function renderLayout(container, node, opts = {}) {
  const doc = container.ownerDocument || document;
  const width = opts.width ?? container.clientWidth ?? 0;
  const height = opts.height ?? container.clientHeight ?? 0;
  const boxes = layoutToBoxes(node, { ...opts, width, height });
  const visible = new Map(boxes.filter((b) => b.visible).map((b) => [b.paneId, b]));
  const elements = new Map();

  function build(current, extent) {
    const paneId = asLeaf(current);
    if (paneId !== null) {
      const box = visible.get(paneId);
      if (!box) return null; // collapsed away in narrow mode
      const el = makeLeafElement(doc, box, opts);
      elements.set(paneId, el);
      return el;
    }
    const split = asSplit(current);
    if (!split) return null;

    const [firstPx, secondPx] = splitSizes(
      split.sideBySide ? extent.width : extent.height, split.ratio);
    const firstExtent = split.sideBySide
      ? { width: firstPx, height: extent.height } : { width: extent.width, height: firstPx };
    const secondExtent = split.sideBySide
      ? { width: secondPx, height: extent.height } : { width: extent.width, height: secondPx };
    const firstEl = build(split.first, firstExtent);
    const secondEl = build(split.second, secondExtent);
    // In narrow mode all but one branch is empty, so a split with a single
    // surviving child renders as that child — no wrapper, no divider.
    if (!firstEl) return secondEl;
    if (!secondEl) return firstEl;

    const el = doc.createElement("div");
    el.className = split.sideBySide ? "split split-row" : "split split-column";
    el.style.display = "flex";
    el.style.flexDirection = split.sideBySide ? "row" : "column";
    el.style.minWidth = "0";
    el.style.minHeight = "0";
    setFlex(firstEl, split.ratio);
    setFlex(secondEl, 1 - split.ratio);

    const divider = doc.createElement("div");
    divider.className = split.sideBySide ? "divider divider-vertical" : "divider divider-horizontal";
    wireDivider(divider, firstEl, secondEl, split.sideBySide,
                split.sideBySide ? extent.width : extent.height, opts.onPaneResize);

    el.appendChild(firstEl);
    el.appendChild(divider);
    el.appendChild(secondEl);
    return el;
  }

  const root = build(node, { width, height });
  if (root) {
    setFlex(root, 1);
    container.replaceChildren(root);
  } else {
    container.replaceChildren();
  }
  return elements;
}
