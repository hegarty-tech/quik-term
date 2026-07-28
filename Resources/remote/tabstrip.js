// The tab strip: one button per tab, labelled with the tab's title and
// accented with its colour.
//
// The v1 client rendered one button per *pane* labelled `${tab.title}·${pane.title}`,
// which on a real desktop session meant eleven identical grey buttons reading
// "Job Costing·%1", "Job Costing·%2" … — pane ids leaking into the UI and no
// way to tell tabs apart. A tab is one button here; its panes are rendered as
// splits by layout.js, and only their count shows in the strip.
"use strict";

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
