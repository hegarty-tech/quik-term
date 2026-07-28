// Browser-safe keyboard shortcuts for the remote client, and the single
// source of truth for what a chord does. help.js renders straight off
// SHORTCUTS below, so the bindings shown to the user and the ones actually
// wired up can never drift (see docs/superpowers/specs/
// 2026-07-28-remote-ui-parity-design.md, "Client architecture" > Shortcuts).
//
// Matching is on `event.code` (the physical key), not `event.key`: with
// Shift held, `key` reflects the shifted character — ctrl+shift+1 types "!"
// on a US layout — which would make the digit chords layout-dependent.
// `code` (e.g. "Digit1", "KeyT") is unaffected by Shift or keyboard layout.
"use strict";

function isChord(event) {
  return !!event.ctrlKey && !!event.shiftKey && !event.altKey && !event.metaKey;
}

function chord(code) {
  return (event) => isChord(event) && event.code === code;
}

const DIGIT = /^Digit([1-9])$/;

function digitAction(event) {
  if (!isChord(event)) return null;
  const match = DIGIT.exec(event.code || "");
  return match ? `tab-${match[1]}` : null;
}

/**
 * The web shortcut table. Each row is both a dispatch source (`match`,
 * consulted by `matchShortcut`) and the display source for help.js.
 * The digit row is a single entry here — one line in the help overlay,
 * matching the design doc's table — but `matchShortcut` expands it to a
 * concrete `tab-1`..`tab-9` action.
 */
export const SHORTCUTS = [
  { action: "new-tab", label: "New tab", web: "ctrl+shift+T", desktop: "cmd+t",
    match: chord("KeyT") },
  { action: "close", label: "Close pane/tab", web: "ctrl+shift+W", desktop: "cmd+w",
    match: chord("KeyW") },
  { action: "tab", label: "Tab 1..9", web: "ctrl+shift+1..9", desktop: "cmd+1..9",
    match: (event) => digitAction(event) !== null },
  { action: "cycle-tab", label: "Cycle tab", web: "ctrl+shift+Tab", desktop: "ctrl+tab",
    match: chord("Tab") },
  { action: "next-pane", label: "Next pane", web: "ctrl+shift+]", desktop: "—",
    match: chord("BracketRight") },
  { action: "palette", label: "Palette", web: "ctrl+shift+P", desktop: "cmd+shift+p",
    match: chord("KeyP") },
  { action: "files", label: "File browser", web: "ctrl+shift+F", desktop: "cmd+shift+f",
    match: chord("KeyF") },
  { action: "help", label: "Help", web: "ctrl+shift+H", desktop: "cmd+h",
    match: chord("KeyH") },
];

/**
 * @param {{code?:string, ctrlKey?:boolean, shiftKey?:boolean, altKey?:boolean,
 *   metaKey?:boolean}} event - a real or fake KeyboardEvent-like object.
 * @returns {?string} the concrete action name — `tab-1`..`tab-9` for the
 *   digit row, otherwise the row's `action` — or null if nothing matched.
 */
export function matchShortcut(event) {
  const digit = digitAction(event);
  if (digit) return digit;
  for (const row of SHORTCUTS) {
    if (row.action !== "tab" && row.match(event)) return row.action;
  }
  return null;
}

/**
 * Looks up `event` against SHORTCUTS and, on a match, prevents its default
 * handling (so xterm never sees it) and invokes `handlers[action]`. Meant to
 * be wired to a capture-phase `keydown` listener on `window`, which runs
 * before the event reaches xterm's own element — capture fires top-down,
 * before the target's (bubble-phase) listeners do.
 *
 * @param {object} event
 * @param {Object<string, (event: object) => void>} [handlers]
 * @returns {boolean} true if the event matched (and was consumed).
 */
export function handleShortcut(event, handlers) {
  const action = matchShortcut(event);
  if (!action) return false;
  if (typeof event.preventDefault === "function") event.preventDefault();
  if (typeof event.stopPropagation === "function") event.stopPropagation();
  const handler = handlers && handlers[action];
  if (handler) handler(event);
  return true;
}
