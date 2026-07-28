// The `sessions` model: tabs, panes, colours, and (from later tasks) the
// layout tree. Wire shape is `TabInfo`/`PaneInfo`/`LayoutNode` in
// Sources/QuikTermControl/ControlProtocol.swift.
"use strict";

/**
 * Normalizes a `sessions` server message into the shape the client
 * renders from.
 *
 * @param {{tabs?: Array<object>}} msg - a decoded `sessions` message.
 * @returns {{tabs: Array<{id: string, title: string, color: ?string,
 *   layout: ?object, panes: Array<{id: string, title: string,
 *   pwd: ?string, busy: boolean, focused: boolean}>}>}}
 */
export function parseSessions(msg) {
  const rawTabs = (msg && msg.tabs) || [];
  return {
    tabs: rawTabs.map((tab) => ({
      id: tab.id,
      title: tab.title,
      color: tab.color ?? null,
      layout: tab.layout ?? null,
      panes: (tab.panes || []).map((pane) => ({
        id: pane.id,
        // PaneInfo.title is the user's custom pane name and takes
        // precedence; `name` is the legacy fallback, and the raw id is
        // the last resort so the tab strip never shows a blank label.
        title: pane.title || pane.name || pane.id,
        pwd: pane.pwd ?? null,
        busy: !!pane.busy,
        focused: !!pane.focused,
      })),
    })),
  };
}
