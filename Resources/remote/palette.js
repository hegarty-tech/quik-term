// Command palette overlay: filters the server's `palette` payload
// (commands, saved tabs, actions), plus one client-only synthetic row
// ("Save Tab As…", which has no server-side entry — see `saveCurrentTab` in
// AppControlFacade.swift, reached only via `palette-run{kind:"save-tab"}`).
// Palette actions are deliberately limited to what the server exposes
// (Reload Config today) — this module never invents UI for Quit, Hide
// Panel, or Edit Config.
"use strict";

import { caretOf, focusField } from "./overlay.js";

/**
 * @param {Array<{id:string,name:string,detail:string,color?:?string}>} entries
 * @param {string} query
 * @returns {Array} the entries whose name or detail contains `query`,
 *   case-insensitively. An empty/blank query matches everything.
 */
export function filterEntries(entries, query) {
  const q = (query || "").trim().toLowerCase();
  if (!q) return entries;
  return entries.filter((entry) => {
    const name = (entry.name || "").toLowerCase();
    const detail = (entry.detail || "").toLowerCase();
    return name.includes(q) || detail.includes(q);
  });
}

/** The client-only "Save Tab As…" row, injected into Actions. */
export const SAVE_TAB_ENTRY = Object.freeze({
  id: "__save-tab__", name: "Save Tab As…", detail: "save the active tab's layout", color: null,
});

/**
 * Groups and filters a `palette` payload into the three sections the
 * overlay renders, each entry tagged with the `kind` `palette-run` needs.
 *
 * @param {{commands?:Array,savedTabs?:Array,actions?:Array}} payload
 * @param {string} query
 * @returns {Array<{title:string, entries:Array}>}
 */
export function buildSections(payload, query) {
  const commands = filterEntries((payload && payload.commands) || [], query)
    .map((entry) => ({ ...entry, kind: "command" }));
  const savedTabs = filterEntries((payload && payload.savedTabs) || [], query)
    .map((entry) => ({ ...entry, kind: "saved-tab" }));
  const actions = filterEntries([...((payload && payload.actions) || []), SAVE_TAB_ENTRY], query)
    .map((entry) => ({ ...entry, kind: entry.id === SAVE_TAB_ENTRY.id ? "save-tab" : "action" }));
  return [
    { title: "Commands", entries: commands },
    { title: "Saved Tabs", entries: savedTabs },
    { title: "Actions", entries: actions },
  ];
}

/** Flattens sections into the order rows are drawn/keyboard-navigated in. */
export function flattenSections(sections) {
  return sections.flatMap((section) => section.entries);
}

/**
 * Resolves what `palette-run` message running `entry` should send —
 * pure, so it can be tested without any DOM.
 *
 * @param {{kind:string,id:string}} entry - a section-tagged entry from
 *   `buildSections`.
 * @param {{streamId?: ?number, promptedName?: string}} [opts] - `streamId`
 *   is the focused pane's live stream id (required for `command`, which
 *   types into whatever pane that stream is currently attached to).
 *   `promptedName` is the inline-entered name for "Save Tab As…".
 * @returns {?object} the message to send, or null if not runnable yet
 *   (a `save-tab` with no name typed — this is not an error, just "ask the
 *   user for a name first").
 */
export function paletteRunMessage(entry, { streamId, promptedName } = {}) {
  if (!entry) return null;
  switch (entry.kind) {
    case "command":
      return { type: "palette-run", kind: "command", id: entry.id, streamId };
    case "saved-tab":
      return { type: "palette-run", kind: "saved-tab", id: entry.id };
    case "action":
      return { type: "palette-run", kind: "action", id: entry.id };
    case "save-tab": {
      const name = (promptedName || "").trim();
      return name ? { type: "palette-run", kind: "save-tab", name } : null;
    }
    default:
      return null;
  }
}

function clampIndex(index, length) {
  if (length <= 0) return -1;
  return Math.min(Math.max(index, 0), length - 1);
}

/**
 * Renders the palette into `root` (the overlay backdrop) and wires its own
 * filtering, keyboard nav, run, and dismissal. Safe to call again on the
 * same `root`.
 *
 * @param {HTMLElement} root
 * @param {{payload?: object, query?: string, selectedIndex?: number,
 *   prompting?: boolean, promptValue?: string, error?: ?string}} [state]
 * @param {{onQueryChange?: (value:string)=>void, onSelectIndex?: (index:number)=>void,
 *   onRun?: (entry:object)=>void, onPromptChange?: (value:string)=>void,
 *   onSubmitPrompt?: ()=>void, onCancelPrompt?: ()=>void, onClose?: ()=>void}} [handlers]
 */
export function renderPalette(root, state = {}, handlers = {}) {
  const doc = root.ownerDocument || document;

  // Captured BEFORE `replaceChildren` below throws the old inputs away.
  // Every keystroke re-renders this whole panel, so without carrying the
  // caret across, typing into the middle of a query would jump to the end
  // after each character.
  const active = doc.activeElement || null;
  const filterCaret = caretOf(root.querySelector(".palette-filter"), active);
  const promptCaret = caretOf(root.querySelector(".palette-prompt-input"), active);

  const query = state.query || "";
  const sections = buildSections(state.payload, query);
  const flat = flattenSections(sections);
  const selectedIndex = clampIndex(state.selectedIndex ?? 0, flat.length);

  const panel = doc.createElement("div");
  panel.className = "overlay-panel palette-panel";

  const title = doc.createElement("h2");
  title.textContent = "Command Palette";
  panel.appendChild(title);

  const input = doc.createElement("input");
  input.className = "palette-filter";
  input.value = query;
  input.placeholder = "Filter commands, saved tabs, actions…";
  input.oninput = (event) => { if (handlers.onQueryChange) handlers.onQueryChange(event.target.value); };
  panel.appendChild(input);

  if (state.error) {
    const err = doc.createElement("div");
    err.className = "palette-error";
    err.textContent = state.error;
    panel.appendChild(err);
  }

  let promptInput = null;
  if (state.prompting) {
    const promptRow = doc.createElement("div");
    promptRow.className = "palette-prompt";
    const label = doc.createElement("label");
    label.textContent = "Save tab as:";
    promptInput = doc.createElement("input");
    promptInput.className = "palette-prompt-input";
    promptInput.value = state.promptValue || "";
    promptInput.oninput = (event) => {
      if (handlers.onPromptChange) handlers.onPromptChange(event.target.value);
    };
    promptRow.appendChild(label);
    promptRow.appendChild(promptInput);
    panel.appendChild(promptRow);
  }

  const list = doc.createElement("div");
  list.className = "palette-list";
  let flatIndex = 0;
  for (const section of sections) {
    if (section.entries.length === 0) continue;
    const header = doc.createElement("div");
    header.className = "palette-section-header";
    header.textContent = section.title;
    list.appendChild(header);

    for (const entry of section.entries) {
      const index = flatIndex;
      flatIndex += 1;
      const row = doc.createElement("div");
      row.className = index === selectedIndex ? "palette-row selected" : "palette-row";
      row.dataset.index = String(index);
      row.dataset.kind = entry.kind;
      row.dataset.id = entry.id;

      const name = doc.createElement("span");
      name.className = "palette-name";
      name.textContent = entry.name;
      row.appendChild(name);

      const detail = doc.createElement("span");
      detail.className = "palette-detail";
      detail.textContent = entry.detail || "";
      row.appendChild(detail);

      row.onclick = () => {
        if (handlers.onSelectIndex) handlers.onSelectIndex(index);
        if (handlers.onRun) handlers.onRun(entry);
      };
      list.appendChild(row);
    }
  }
  if (flat.length === 0) {
    const empty = doc.createElement("div");
    empty.className = "palette-empty";
    empty.textContent = "No matches.";
    list.appendChild(empty);
  }
  panel.appendChild(list);

  root.replaceChildren(panel);
  root.onclick = (event) => {
    if (event.target === root && handlers.onClose) handlers.onClose();
  };
  // Assigned, not addEventListener: every keystroke re-renders this panel,
  // and a listener added per render would stack up — ArrowDown would jump
  // several rows and each stale closure would fight over `selectedIndex`.
  root.onkeydown = (event) => {
    if (event.key === "Escape") {
      if (state.prompting && handlers.onCancelPrompt) handlers.onCancelPrompt();
      else if (handlers.onClose) handlers.onClose();
      return;
    }
    if (state.prompting) {
      if (event.key === "Enter" && handlers.onSubmitPrompt) handlers.onSubmitPrompt();
      return;
    }
    if (event.key === "ArrowDown") {
      if (handlers.onSelectIndex) handlers.onSelectIndex(clampIndex(selectedIndex + 1, flat.length));
      if (event.preventDefault) event.preventDefault();
    } else if (event.key === "ArrowUp") {
      if (handlers.onSelectIndex) handlers.onSelectIndex(clampIndex(selectedIndex - 1, flat.length));
      if (event.preventDefault) event.preventDefault();
    } else if (event.key === "Enter") {
      const entry = flat[selectedIndex];
      if (entry && handlers.onRun) handlers.onRun(entry);
    }
  };

  // Focus the field the user is meant to be typing in — the name prompt when
  // "Save Tab As…" is asking for one, the filter otherwise. Without this the
  // palette is keyboard-dead: focus stays on the terminal underneath and the
  // filter never sees a character (observed live).
  focusField(state.prompting ? promptInput : input,
             state.prompting ? promptCaret : filterCaret);

  return { panel, input, list };
}
