// The tab strip: one button per tab, labelled with the tab's title and
// accented with its colour.
//
// The v1 client rendered one button per *pane* labelled `${tab.title}·${pane.title}`,
// which on a real desktop session meant eleven identical grey buttons reading
// "Job Costing·%1", "Job Costing·%2" … — pane ids leaking into the UI and no
// way to tell tabs apart. A tab is one button here; its panes are rendered as
// splits by layout.js, and only their count shows in the strip.
//
// The strip's *placement* mirrors the desktop: QuikTerm slides in from a
// configured screen edge and draws its tab strip on the opposite side, so a
// user running `edge = "right"` has a vertical strip down the left of the
// window. This client drew a horizontal strip along the top regardless.
"use strict";

import { COLLAPSE_BELOW_PX } from "./layout.js";

/**
 * Viewport width below which the strip is always horizontal, whatever the
 * edge says. Shared with layout.js's collapse threshold deliberately: it is
 * the same judgement — below this the viewport is a phone, and a vertical
 * strip would eat the width that actually matters.
 */
export const STRIP_COLLAPSE_BELOW_PX = COLLAPSE_BELOW_PX;

/** Where the strip goes for each `edge`: the opposite side. */
const OPPOSITE = { top: "bottom", bottom: "top", left: "right", right: "left" };

/** The class names `applyStripPlacement` owns on the app element. */
const SIDE_CLASSES = ["strip-top", "strip-bottom", "strip-left", "strip-right"];

/**
 * Decides which side of the viewport the tab strip occupies, and whether it
 * runs vertically.
 *
 * @param {*} edge - `sessions.edge`: "top"/"bottom"/"left"/"right", or
 *   anything else (including absent) for the horizontal default.
 * @param {{width?: number, collapseBelow?: number}} [opts] - viewport width
 *   in CSS px; a width of 0 or absent means "not measured yet" and does not
 *   trigger the narrow fallback.
 * @returns {{side: "top"|"bottom"|"left"|"right", vertical: boolean}}
 */
export function stripPlacement(edge, opts = {}) {
  const side = (typeof edge === "string" && OPPOSITE[edge]) || "top";
  const vertical = side === "left" || side === "right";
  const collapseBelow = opts.collapseBelow ?? STRIP_COLLAPSE_BELOW_PX;
  const width = opts.width || 0;
  if (vertical && width > 0 && width < collapseBelow) {
    return { side: "top", vertical: false };
  }
  return { side, vertical };
}

/**
 * Applies a placement to the DOM: the app element's flex direction decides
 * which side the strip lands on, and the strip's own `vertical` class
 * switches it to a column of rotated tabs.
 *
 * @param {HTMLElement} appEl - the flex container holding strip and content.
 * @param {HTMLElement} stripEl - the strip itself.
 * @param {{side: string, vertical: boolean}} placement - from `stripPlacement`.
 */
export function applyStripPlacement(appEl, stripEl, placement) {
  for (const name of SIDE_CLASSES) {
    // Removed rather than replaced wholesale: the app element carries other
    // classes, and two side classes at once would leave the strip wherever
    // the stylesheet's order happened to decide.
    appEl.classList.toggle(name, name === `strip-${placement.side}`);
  }
  stripEl.classList.toggle("vertical", placement.vertical);
}

/**
 * Tab accent colours, keyed by the names `TabColor` uses on the wire
 * (Sources/QuikTermCore/Tabs/TabColor.swift). The hexes are the macOS
 * system colours the desktop app draws, so a tab looks the same in both.
 */
export const TAB_COLORS = Object.freeze({
  red: "#FF3B30",
  orange: "#FF9500",
  yellow: "#FFCC00",
  green: "#34C759",
  teal: "#30B0C7",
  blue: "#007AFF",
  purple: "#AF52DE",
  pink: "#FF2D55",
});

/**
 * @param {?string} name - a `TabInfo.color` value, or null/undefined.
 * @returns {?string} the CSS hex for that colour, or null if the tab has no
 *   colour or the server sent a name this client doesn't know.
 */
export function tabColorHex(name) {
  if (!name) return null;
  return Object.prototype.hasOwnProperty.call(TAB_COLORS, name) ? TAB_COLORS[name] : null;
}

// Guards against a pane id ever reaching a label. Tab titles come from the
// user or from the running command, but an unnamed tab has historically
// fallen back to an id-shaped string, and that is exactly what this strip
// must never show.
const ID_SHAPED = /^%\d+$/;

function labelFor(tab, index) {
  const title = typeof tab.title === "string" ? tab.title.trim() : "";
  if (!title || ID_SHAPED.test(title)) return `Tab ${index + 1}`;
  return title;
}

/**
 * Flattens a parsed `sessions` model into what the strip draws.
 *
 * @param {{tabs: Array<object>}|Array<object>|null} sessions - the result of
 *   `parseSessions`, or a bare tab array.
 * @param {?string} [activeTabId] - the tab the *browser* is showing. Omit to
 *   fall back to desktop focus (the tab holding the focused pane), which is
 *   what a freshly loaded page should follow.
 * @returns {Array<{id: string, label: string, color: ?string, colorHex: ?string,
 *   paneCount: number, active: boolean, panes: Array<object>, layout: ?object}>}
 */
export function buildTabModel(sessions, activeTabId) {
  const tabs = Array.isArray(sessions) ? sessions : (sessions && sessions.tabs) || [];
  return tabs.map((tab, index) => {
    const panes = tab.panes || [];
    const active = activeTabId != null && activeTabId !== undefined
      ? tab.id === activeTabId
      : panes.some((pane) => pane.focused);
    return {
      id: tab.id,
      label: labelFor(tab, index),
      color: tab.color ?? null,
      colorHex: tabColorHex(tab.color),
      paneCount: panes.length,
      active,
      panes,
      layout: tab.layout ?? null,
    };
  });
}

/**
 * Draws the strip into `el`, replacing whatever was there.
 *
 * @param {HTMLElement} el - the strip container.
 * @param {Array<object>} model - from `buildTabModel`.
 * @param {{onSelect?: (tabId: string) => void, onClose?: (tabId: string, label: string) => void,
 *   onNew?: () => void}} [handlers]
 */
export function renderTabStrip(el, model, handlers = {}) {
  const doc = el.ownerDocument || document;
  const kids = [];

  for (const tab of model) {
    const button = doc.createElement("button");
    button.className = tab.active ? "tab active" : "tab";
    button.dataset.tabId = tab.id;
    button.title = tab.label;

    if (tab.colorHex) {
      const bar = doc.createElement("span");
      bar.className = "tab-color";
      bar.style.background = tab.colorHex;
      button.appendChild(bar);
    }

    const label = doc.createElement("span");
    label.className = "tab-label";
    label.textContent = tab.label;
    button.appendChild(label);

    if (tab.paneCount > 1) {
      const count = doc.createElement("span");
      count.className = "tab-panes";
      count.textContent = String(tab.paneCount);
      button.appendChild(count);
    }

    const close = doc.createElement("span");
    close.className = "close";
    close.textContent = "×";
    close.onclick = (event) => {
      // Without this the click bubbles to the tab button and closing a
      // background tab would also switch to it mid-teardown.
      event.stopPropagation();
      if (handlers.onClose) handlers.onClose(tab.id, tab.label);
    };
    button.appendChild(close);

    button.onclick = () => {
      if (handlers.onSelect) handlers.onSelect(tab.id);
    };
    kids.push(button);
  }

  const plus = doc.createElement("button");
  // Deliberately not also class "tab": `.tab` must select exactly the real
  // tabs, here and in CSS. Shared styling comes from the `.tab, .tab-new` rule.
  plus.className = "tab-new";
  plus.title = "New tab";
  plus.textContent = "+";
  plus.onclick = () => {
    if (handlers.onNew) handlers.onNew();
  };
  kids.push(plus);

  el.replaceChildren(...kids);
}
