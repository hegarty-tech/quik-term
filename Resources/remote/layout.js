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
 *   focusedPane?: ?string}} [opts] - viewport size in CSS px and the pane
 *   the client considers focused (which decides what survives the collapse).
 * @returns {Array<{paneId: string, flexPath: number[], sideBySide: boolean,
 *   ratio: number, width: number, height: number, visible: boolean}>}
 *   `flexPath` is the child-index path from the root (`[]` for a lone leaf,
 *   `[1, 0]` for the leading child of the trailing split). `ratio` and
 *   `sideBySide` describe the box's own share of, and orientation within,
 *   its parent split.
 */
export function layoutToBoxes(node, opts = {}) {
  const width = opts.width || 0;
  const height = opts.height || 0;
  const collapseBelow = opts.collapseBelow ?? COLLAPSE_BELOW_PX;
  const boxes = [];

  (function walk(current, box, path, sideBySide, ratio) {
    const paneId = asLeaf(current);
    if (paneId !== null) {
      boxes.push({
        paneId, flexPath: path, sideBySide, ratio,
        width: box.width, height: box.height, visible: true,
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
  return boxes;
}

function makeLeafElement(doc, box, opts) {
  const el = doc.createElement("div");
  el.className = box.paneId === opts.focusedPane ? "pane focused" : "pane";
  el.dataset.paneId = box.paneId;
  el.dataset.width = String(box.width);
  el.dataset.height = String(box.height);
  el.style.minWidth = "0";
  el.style.minHeight = "0";
  el.style.position = "relative";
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
 * Nothing is sent to the server: `extentPx` is the parent split's own pixel
 * extent along the drag axis, so a delta converts straight to a ratio.
 */
function wireDivider(divider, firstEl, secondEl, sideBySide, extentPx) {
  let drag = null;
  const axis = (event) => (sideBySide ? event.clientX : event.clientY);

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
  });
  const end = () => { drag = null; };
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
 *   focusedPane?: ?string, onFocus?: (paneId: string) => void}} [opts] -
 *   omit `width`/`height` to measure `container` itself.
 * @returns {Map<string, HTMLElement>} the element hosting each *visible*
 *   leaf, keyed by pane id, in visual order. Callers mount one terminal per
 *   entry; `dataset.width`/`dataset.height` carry the box's pixel size.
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
                split.sideBySide ? extent.width : extent.height);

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
