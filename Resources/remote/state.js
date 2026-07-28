// The `sessions` model: tabs, panes, colours, and (from later tasks) the
// layout tree. Wire shape is `TabInfo`/`PaneInfo`/`LayoutNode` in
// Sources/QuikTermControl/ControlProtocol.swift.
"use strict";

/**
 * Normalizes a `sessions` server message into the shape the client
 * renders from.
 *
 * @param {{tabs?: Array<object>, edge?: string}} msg - a decoded `sessions`
 *   message.
 * @returns {{edge: ?string, tabs: Array<{id: string, title: string,
 *   color: ?string, layout: ?object, panes: Array<{id: string, title: string,
 *   pwd: ?string, busy: boolean, focused: boolean}>}>}} `edge` is the screen
 *   edge QuikTerm slides in from on the desktop, and decides which side the
 *   tab strip renders on (tabstrip.js's `stripPlacement`). Null on a server
 *   that doesn't send it, which leaves the client on its horizontal default.
 */
export function parseSessions(msg) {
  const rawTabs = (msg && msg.tabs) || [];
  return {
    edge: (msg && msg.edge) ?? null,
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
