// QuikTerm remote client: DOM wiring only.
//
//   protocol.js  socket lifecycle, auth, framing, reconnect
//   state.js     the `sessions` model
//   tabstrip.js  one button per tab, with colour and pane count
//   layout.js    a tab's split tree as nested flexboxes
//   panes.js     one terminal per visible leaf, each on its own stream
//   shortcuts.js the tmux-style leader key: binding table and state machine
//   help.js      the static shortcuts overlay, generated from shortcuts.js
//   palette.js   the command palette overlay: filter, keyboard nav, run
//   files.js     the file browser overlay: tree, cd/open, keyboard nav
//
// See RemoteMessages.swift for the wire protocol.
"use strict";

import { connect, readToken } from "./protocol.js";
import { parseSessions } from "./state.js";
import { buildTabModel, renderTabStrip, tabColorHex,
         stripPlacement, applyStripPlacement } from "./tabstrip.js";
import { renderLayout, layoutToBoxes, layoutStructure, layoutRatios, applyRatios,
         paneMount, COLLAPSE_BELOW_PX, PANE_HEADER_PX } from "./layout.js";
import { createPaneManager } from "./panes.js";
import { createShortcuts } from "./shortcuts.js";
import { renderHelp } from "./help.js";
import { renderPalette, paletteRunMessage } from "./palette.js";
import { renderFiles, activateMessage, parentListMessage } from "./files.js";

const token = readToken();

const appEl = document.getElementById("app");
const tabsEl = document.getElementById("tabs");
const switcherEl = document.getElementById("paneSwitcher");
const layoutEl = document.getElementById("layout");
const statusEl = document.getElementById("status");

// The leader-key state machine. Created with the built-in default so the
// keyboard works from the first paint; `hello` re-points it at the user's
// configured leader as soon as it arrives.
const shortcuts = createShortcuts();

let client = null;
let tabs = [];              // the parsed `sessions` model
// The desktop's slide-in edge; the tab strip renders on the opposite side,
// mirroring QuikTerm itself. Null until a `sessions` says otherwise, which
// leaves the strip horizontal along the top.
let sessionsEdge = null;
let activeTabId = null;     // the tab this browser is showing
let paneElements = new Map();
// Set when the user picks a pane themselves, so a `sessions` push carrying
// the desktop's focus doesn't yank the collapsed view back.
let focusOverride = null;
// Identifies the currently mounted DOM: tab, split *structure*, and (when
// collapsed) which leaf survives. Re-rendering only when this changes is
// what keeps a routine `sessions` push — a title or busy flag ticking over —
// from tearing down every terminal and losing its scrollback.
let mountedSignature = null;
// The split ratios the mounted flex values were computed from (see
// layoutRatios). Ratios are NOT part of the signature: they move without the
// structure changing, and remounting for them would replay every terminal on
// the next prompt. When only these change the existing elements are
// re-apportioned in place; when they don't change at all nothing is touched,
// so a divider the user dragged survives until the desktop's own divider
// actually moves.
let mountedRatios = null;

// Rough cell size, used only to guess a pane's cols/rows before its
// terminal exists. The terminal fits itself on open and its real size wins.
const CELL_W = 9;
const CELL_H = 18;

function showStatus(text) {
  statusEl.textContent = text;
  statusEl.style.display = "block";
}
function hideStatus() {
  statusEl.style.display = "none";
}

// --- terminals -----------------------------------------------------------

/** Builds one xterm bound to a leaf's element, sized to that leaf's box. */
function createTerminal({ element, cols, rows }) {
  const term = new Terminal({
    fontFamily: "Menlo, monospace", fontSize: 13,
    scrollback: 5000, allowProposedApi: true,
    cols: Math.max(2, cols), rows: Math.max(2, rows),
  });
  const fit = new FitAddon.FitAddon();
  term.loadAddon(fit);
  term.open(element);
  term.attachCustomKeyEventHandler(() => true);
  try {
    fit.fit();
  } catch {
    // The element may not be laid out yet; the resize pass fits it later.
  }
  // Copy-on-select, matching QuikTerm (needs HTTPS or localhost).
  term.onSelectionChange(() => {
    const selection = term.getSelection();
    if (selection && navigator.clipboard) {
      navigator.clipboard.writeText(selection).catch(() => {});
    }
  });
  return {
    get cols() { return term.cols; },
    get rows() { return term.rows; },
    write: (bytes) => term.write(bytes),
    reset: () => term.reset(),
    focus: () => term.focus(),
    dispose: () => term.dispose(),
    // The ctrl latch is applied here, on the way out of the terminal, so
    // panes.js stays purely about streams.
    onData: (cb) => term.onData((data) => cb(applyLatchedCtrl(data))),
    onResize: (cb) => term.onResize(cb),
    fit: () => { try { fit.fit(); } catch { /* detached */ } },
  };
}

// iOS accessory row: ctrl latches for exactly one following keystroke.
let ctrlLatched = false;

function setCtrlLatch(on) {
  ctrlLatched = on;
  document.getElementById("ctrlKey").classList.toggle("latched", on);
}

function applyLatchedCtrl(data) {
  if (!ctrlLatched || data.length !== 1) return data;
  setCtrlLatch(false);
  const code = data.toUpperCase().charCodeAt(0);
  return code >= 64 && code <= 95 ? String.fromCharCode(code & 31) : data;
}

const manager = createPaneManager({
  // The socket is created below; forwarding keeps the manager independent
  // of when that happens and of reconnects swapping the underlying socket.
  client: {
    send: (msg) => client && client.send(msg),
    sendBinary: (streamId, data) => client && client.sendBinary(streamId, data),
  },
  createTerminal,
});

// --- rendering -----------------------------------------------------------

function activeTab() {
  return tabs.find((t) => t.id === activeTabId) || tabs[0] || null;
}

/** An unsplit tab may carry no tree; synthesize one from its single pane. */
function layoutNodeFor(tab) {
  if (tab.layout) return tab.layout;
  const pane = tab.panes.find((p) => p.focused) || tab.panes[0];
  return pane ? { leaf: { pane: pane.id } } : null;
}

/** Our focus if it's still in this tab, else the desktop's, else the first. */
function focusedPaneFor(tab) {
  const ours = manager.focusedPaneId();
  if (ours && tab.panes.some((p) => p.id === ours)) return ours;
  const pane = tab.panes.find((p) => p.focused) || tab.panes[0];
  return pane ? pane.id : null;
}

/** Index of the active tab within `tabs`, or -1 if none is active yet. */
function activeTabIndex() {
  const tab = activeTab();
  return tab ? tabs.findIndex((t) => t.id === tab.id) : -1;
}

function selectTabByIndex(index) {
  if (index < 0 || index >= tabs.length) return; // no such tab: leave the view alone
  activeTabId = tabs[index].id;
  focusOverride = null;
  render();
}

/** leader n / leader p: the desktop's `ctrl+tab`, wrapping around either end. */
function cycleTab(direction) {
  if (tabs.length === 0) return;
  const index = activeTabIndex();
  const next = ((index < 0 ? 0 : index) + direction + tabs.length) % tabs.length;
  selectTabByIndex(next);
}

/** leader o: steps focus to the next visible pane in the active tab. */
/**
 * Moves focus to the next pane of the active tab in visual order.
 *
 * @param {number} [step] - 1 for the next pane, -1 for the previous one.
 */
function cycleFocusedPane(step = 1) {
  const tab = activeTab();
  if (!tab || tab.panes.length < 2) return;
  const width = layoutEl.clientWidth || window.innerWidth || 0;
  const height = layoutEl.clientHeight || window.innerHeight || 0;
  const boxes = layoutToBoxes(layoutNodeFor(tab), { width, height, focusedPane: focusedPaneFor(tab) });
  const ids = boxes.map((b) => b.paneId);
  if (ids.length < 2) return;
  const index = ids.indexOf(focusedPaneFor(tab));
  const from = index < 0 ? 0 : index;
  // + ids.length keeps the modulo positive when stepping backwards.
  const next = ids[(from + step + ids.length) % ids.length];
  manager.focus(next);
  focusOverride = next;
  render();
}

/**
 * leader x: closes the focused pane, or the whole tab if it is the only
 * pane — `close-tab` accepts either a pane or a tab id and the facade
 * dispatches accordingly (Sources/QuikTermCore/Control/AppControlFacade.swift).
 */
function closeFocused() {
  const paneId = manager.focusedPaneId();
  if (!paneId) return;
  client.send({ type: "close-tab", target: paneId });
}

/**
 * Splits the focused pane. `sideBySide` true puts the new pane to the right
 * (the desktop's cmd+d), false below it (cmd+shift+d).
 *
 * Addressed by stream id rather than pane id so the server splits the pane
 * this client is actually looking at. A stream that isn't attached is answered
 * with not_found and the connection survives, but there is nothing to split
 * then anyway, so don't send.
 *
 * @param {boolean} sideBySide
 */
function splitFocused(sideBySide) {
  const streamId = focusedStreamId();
  if (streamId === null) return;
  client.send({ type: "split", streamId, sideBySide });
}

/**
 * The focused pane's live stream id, or null if it has none right now (no
 * pane focused, or its stream is still gated/detached). Never guess here:
 * `fs-cd`/`palette-run{kind:"command"}` on a streamId that isn't attached
 * is a protocol error and disconnects the client.
 */
function focusedStreamId() {
  const paneId = manager.focusedPaneId();
  const pane = manager.panes().find((p) => p.paneId === paneId);
  return pane && !pane.dead ? pane.streamId : null;
}

function markFocus(paneId) {
  for (const [id, el] of paneElements) el.classList.toggle("focused", id === paneId);
  for (const button of switcherEl.children) {
    button.classList.toggle("active", button.dataset.paneId === paneId);
  }
}

/**
 * Pane ids are internal; never label a control with one. The desktop's own
 * fallback for an unnamed pane is its cwd's last component (`job-costing`),
 * so fall back the same way before resorting to a position — a server that
 * hasn't been taught to send that yet still reads like the desktop.
 */
function paneLabel(tab, paneId, index) {
  const pane = tab.panes.find((p) => p.id === paneId);
  const title = pane && typeof pane.title === "string" ? pane.title.trim() : "";
  if (title && !/^%\d+$/.test(title)) return title;
  const pwd = pane && typeof pane.pwd === "string" ? pane.pwd : "";
  const base = pwd.replace(/\/+$/, "").split("/").pop();
  if (base) return base;
  if (pwd === "/") return "/";
  return `Pane ${index + 1}`;
}

/**
 * The accent for one pane's header dot.
 *
 * A pane carries its own colour on the desktop — colouring one pane of a
 * split doesn't colour its neighbour — so the pane's own is used when it has
 * one, and the tab's only as a fallback for panes the user never coloured.
 * Reading the tab's colour for every pane, as this first did, painted every
 * header in a split the same shade and disagreed with the desktop.
 *
 * @param {{color?: ?string, panes?: Array<{id: string, color?: ?string}>}} tab
 * @param {string} paneId
 * @returns {?string} a hex colour, or null when neither is set.
 */
function paneAccentHex(tab, paneId) {
  const pane = (tab.panes || []).find((p) => p.id === paneId);
  return tabColorHex(pane && pane.color ? pane.color : tab.color);
}

/**
 * Pushes the current titles and accent onto already-mounted pane headers.
 * Titles track the pane's cwd and so change on essentially every shell
 * prompt, while the mounted signature deliberately ignores them — without
 * this a header would freeze at whatever it read when the tab was first
 * rendered. Same reasoning as `markFocus`.
 */
function updatePaneHeaders(tab, boxes) {
  for (const [paneId, el] of paneElements) {
    const header = el.children[0];
    if (!header || !header.classList.contains("pane-header")) continue;
    const index = Math.max(0, boxes.findIndex((b) => b.paneId === paneId));
    const label = paneLabel(tab, paneId, index);
    const title = header.querySelector(".pane-title");
    if (title) title.textContent = label;
    header.title = label;
    const dot = header.querySelector(".pane-dot");
    const colorHex = paneAccentHex(tab, paneId);
    if (dot && colorHex) dot.style.background = colorHex;
  }
}

/**
 * The collapsed layout shows one leaf, so the tab's other panes need a way
 * back; picking one re-renders (the choice is part of the signature).
 */
function renderPaneSwitcher(tab, boxes, focusedPane, narrow) {
  if (!narrow || boxes.length < 2) {
    switcherEl.replaceChildren();
    switcherEl.style.display = "none";
    return;
  }
  switcherEl.style.display = "flex";
  switcherEl.replaceChildren(...boxes.map((box, index) => {
    const button = document.createElement("button");
    button.className = box.paneId === focusedPane ? "pane-tab active" : "pane-tab";
    button.dataset.paneId = box.paneId;
    button.textContent = paneLabel(tab, box.paneId, index);
    button.onclick = () => {
      manager.focus(box.paneId);
      focusOverride = box.paneId;
      render();
    };
    return button;
  }));
}

function render() {
  // Placement first: it decides whether the strip takes width or height, so
  // measuring #layout before applying it would size the panes off the
  // previous orientation.
  applyStripPlacement(appEl, tabsEl,
    stripPlacement(sessionsEdge, { width: window.innerWidth || 0 }));

  const model = buildTabModel(tabs, activeTab() ? activeTab().id : null);
  renderTabStrip(tabsEl, model, {
    onSelect: (tabId) => {
      if (tabId === activeTabId) return;
      activeTabId = tabId;
      focusOverride = null;
      render();
    },
    onClose: (tabId, label) => {
      if (confirm(`Close tab "${label}"?`)) client.send({ type: "close-tab", target: tabId });
    },
    onNew: () => client.send({ type: "create-tab" }),
  });

  const tab = activeTab();
  if (!tab) {
    activeTabId = null;
    mountedSignature = null;
    mountedRatios = null;
    paneElements = new Map();
    layoutEl.replaceChildren();
    switcherEl.replaceChildren();
    manager.show([]);
    return;
  }
  activeTabId = tab.id;

  const node = layoutNodeFor(tab);
  const width = layoutEl.clientWidth || window.innerWidth || 0;
  const height = layoutEl.clientHeight || window.innerHeight || 0;
  const narrow = width > 0 && width < COLLAPSE_BELOW_PX;
  const focusedPane = (focusOverride && tab.panes.some((p) => p.id === focusOverride))
    ? focusOverride : focusedPaneFor(tab);
  // A split tab draws a title strip on each pane, like the desktop; that
  // strip is part of the pane box, so layoutToBoxes takes it out of the
  // height the terminals are sized from.
  const boxOpts = { width, height, focusedPane, headerPx: PANE_HEADER_PX };
  const boxes = layoutToBoxes(node, boxOpts);
  const headered = boxes.some((b) => b.header);

  // Deliberately excludes the viewport size: a window resize refits the
  // existing terminals in place rather than rebuilding them. And the split
  // ratios (see layoutStructure/mountedRatios): those are applied to the
  // mounted elements instead of remounting for them. Pane *titles* are out
  // too — they follow the cwd and so change on every prompt — but whether
  // headers exist at all is in, since that changes the DOM.
  const signature = JSON.stringify(
    [tab.id, layoutStructure(node), narrow, narrow ? focusedPane : null, headered]);
  const ratios = JSON.stringify(layoutRatios(node));
  if (signature === mountedSignature) {
    if (ratios !== mountedRatios) {
      mountedRatios = ratios;
      applyRatios(layoutEl, node, boxOpts);
    }
    markFocus(focusedPane);
    updatePaneHeaders(tab, boxes);
    renderPaneSwitcher(tab, boxes, focusedPane, narrow);
    return;
  }
  mountedSignature = signature;
  mountedRatios = ratios;

  paneElements = renderLayout(layoutEl, node, {
    ...boxOpts,
    paneTitle: (paneId) => paneLabel(
      tab, paneId, Math.max(0, boxes.findIndex((b) => b.paneId === paneId))),
    dotColor: (paneId) => paneAccentHex(tab, paneId),
    // Dragging a divider is the one resize the window never hears about, so
    // it has to refit the terminals itself; fitAll's own onResize tells the
    // ptys their new grid.
    onPaneResize: fitAll,
    onFocus: (paneId) => {
      manager.focus(paneId);
      focusOverride = paneId;
      markFocus(paneId);
    },
  });
  manager.show([...paneElements].map(([paneId, element]) => ({
    // The body, not the pane: a headered pane's top padding is the title
    // strip, and the fit addon would count it as terminal space. See paneMount.
    paneId, element: paneMount(element),
    cols: Math.max(2, Math.floor(Number(element.dataset.width) / CELL_W)),
    rows: Math.max(2, Math.floor(Number(element.dataset.height) / CELL_H)),
  })));
  if (focusedPane) manager.focus(focusedPane);
  renderPaneSwitcher(tab, boxes, focusedPane, narrow);
  markFocus(focusedPane);
}

function fitAll() {
  for (const pane of manager.panes()) {
    if (pane.terminal.fit) pane.terminal.fit();
  }
}

// --- overlays --------------------------------------------------------------
//
// help.js/palette.js/files.js each render into their own backdrop and own
// their internal interaction (filtering, keyboard nav, dismiss-on-Esc,
// dismiss-on-outside-click); this section is the open/close plumbing shared
// by all three, the request each overlay needs on open (palette-list,
// fs-list — neither has a `sessions`-style push update), and the
// shortcut/accessory-row wiring that reaches them.

const overlays = {
  help: document.getElementById("helpOverlay"),
  palette: document.getElementById("paletteOverlay"),
  files: document.getElementById("filesOverlay"),
};
let openOverlayName = null;

function closeOverlay() {
  if (!openOverlayName) return;
  overlays[openOverlayName].classList.remove("open");
  overlays[openOverlayName].replaceChildren();
  openOverlayName = null;
  manager.focus(manager.focusedPaneId()); // keyboard input goes back to the terminal
}

function openOverlay(name, fill) {
  for (const [key, el] of Object.entries(overlays)) el.classList.toggle("open", key === name);
  openOverlayName = name;
  fill(overlays[name]);
}

/** leader , / f / ? (and the matching accessory-row button) toggle their overlay. */
function toggleOverlay(name, openFn) {
  if (openOverlayName === name) closeOverlay();
  else openFn();
}

function fillHelp(root) {
  renderHelp(root, { onClose: closeOverlay, leader: shortcuts.leaderLabel() });
}
function openHelp() { openOverlay("help", fillHelp); }

// palette-list is asked for fresh every time the overlay opens — the list
// (commands, saved tabs) can change between opens and there is no push
// update for it, unlike `sessions`.
let paletteState = {
  payload: { commands: [], savedTabs: [], actions: [] },
  query: "", selectedIndex: 0, prompting: false, promptValue: "", error: null,
};

function renderPaletteOverlay() {
  renderPalette(overlays.palette, paletteState, {
    onQueryChange: (query) => {
      paletteState = { ...paletteState, query, selectedIndex: 0, error: null };
      renderPaletteOverlay();
    },
    onSelectIndex: (selectedIndex) => {
      paletteState = { ...paletteState, selectedIndex };
      renderPaletteOverlay();
    },
    onPromptChange: (promptValue) => {
      paletteState = { ...paletteState, promptValue };
      renderPaletteOverlay();
    },
    onSubmitPrompt: () => runPaletteEntry({ kind: "save-tab" }),
    onCancelPrompt: () => {
      paletteState = { ...paletteState, prompting: false, promptValue: "" };
      renderPaletteOverlay();
    },
    onRun: runPaletteEntry,
    onClose: closeOverlay,
  });
}

/** Running "Save Tab As…" the first time switches into the inline prompt. */
function runPaletteEntry(entry) {
  if (entry.kind === "save-tab" && !paletteState.prompting) {
    paletteState = { ...paletteState, prompting: true, promptValue: "", error: null };
    renderPaletteOverlay();
    return;
  }
  const streamId = entry.kind === "command" ? focusedStreamId() : undefined;
  if (entry.kind === "command" && streamId === null) {
    paletteState = { ...paletteState, error: "no focused pane to run this in" };
    renderPaletteOverlay();
    return;
  }
  const message = paletteRunMessage(entry, { streamId, promptedName: paletteState.promptValue });
  if (!message) return; // save-tab submitted with a blank name: stay in the prompt
  client.send(message);
  if (entry.kind === "save-tab") {
    paletteState = { ...paletteState, prompting: false, promptValue: "" };
    renderPaletteOverlay();
  } else {
    closeOverlay();
  }
}

// The empty first render goes through renderPaletteOverlay, not a stripped
// `{onClose}` call: the overlay is already on screen and focused while
// `palette-list` is in flight, so typing into the filter or hitting an arrow
// key during that round trip must work rather than be dropped on the floor.
function fillPalette() {
  paletteState = {
    payload: { commands: [], savedTabs: [], actions: [] },
    query: "", selectedIndex: 0, prompting: false, promptValue: "", error: null,
  };
  client.send({ type: "palette-list" });
  renderPaletteOverlay();
}
function openPalette() { openOverlay("palette", fillPalette); }

// fs-list is asked for fresh every time the overlay opens, rooted at the
// focused pane's cwd (path omitted -> server default). There is no push
// update for a listing, unlike `sessions`.
let filesState = { listing: null, selectedIndex: 0, error: null };

function renderFilesOverlay() {
  renderFiles(overlays.files, filesState, {
    onSelectIndex: (selectedIndex) => {
      filesState = { ...filesState, selectedIndex };
      renderFilesOverlay();
    },
    onUp: () => {
      const message = parentListMessage(filesState.listing);
      if (message) client.send(message); // fs-listing reply re-renders with the new root
    },
    onActivate: (row) => {
      if (row.kind === "dir") {
        const streamId = focusedStreamId();
        if (streamId === null) {
          filesState = { ...filesState, error: "no focused pane to cd in" };
          renderFilesOverlay();
          return;
        }
        client.send(activateMessage(row, { path: filesState.listing.path, streamId }));
        closeOverlay();
      } else {
        client.send(activateMessage(row, { path: filesState.listing.path }));
      }
    },
    onClose: closeOverlay,
  });
}

/** Full handler set on the first render too — see fillPalette. */
function fillFiles() {
  filesState = { listing: null, selectedIndex: 0, error: null };
  client.send({ type: "fs-list" }); // no path: defaults to the focused pane's cwd
  renderFilesOverlay();
}
function openFiles() { openOverlay("files", fillFiles); }

// --- protocol ------------------------------------------------------------

function handleMessage(msg) {
  if (manager.handleMessage(msg)) return;

  if (msg.type === "authed") {
    // A reconnect: every pane we were showing re-attaches on its own id and
    // replays its own ring. On a first connect there is nothing to re-attach
    // and the `sessions` push that follows does the initial render.
    manager.reattach();
  } else if (msg.type === "sessions") {
    const parsed = parseSessions(msg);
    tabs = parsed.tabs;
    sessionsEdge = parsed.edge;
    render();
    fitAll();
  } else if (msg.type === "palette") {
    paletteState = {
      ...paletteState,
      payload: { commands: msg.commands || [], savedTabs: msg.savedTabs || [], actions: msg.actions || [] },
    };
    if (openOverlayName === "palette") renderPaletteOverlay();
  } else if (msg.type === "fs-listing") {
    filesState = { listing: { path: msg.path, parent: msg.parent ?? null, entries: msg.entries || [] },
      selectedIndex: 0, error: null };
    if (openOverlayName === "files") renderFilesOverlay();
  } else if (msg.type === "error") {
    // auth/unauthorized and hello-version errors are handled inside
    // protocol.js and never reach here. A stale palette entry answers
    // `error{code:"not_found"}`, and an unreadable/missing path answers
    // `error{code:"fs"}` — the connection survives both, and each renders
    // inline in its overlay rather than the terminal, leaving it open and
    // usable.
    if (msg.code === "not_found" && openOverlayName === "palette") {
      paletteState = { ...paletteState, error: msg.message };
      renderPaletteOverlay();
      return;
    }
    if (msg.code === "fs" && openOverlayName === "files") {
      filesState = { ...filesState, error: msg.message };
      renderFilesOverlay();
      return;
    }
    const focused = manager.panes().find((p) => p.paneId === manager.focusedPaneId());
    if (focused) focused.terminal.write(`\r\n[${msg.code}: ${msg.message}]\r\n`);
  }
}

function handleStatus({ state, message }) {
  if (state === "open") {
    hideStatus();
  } else if (state === "reconnecting") {
    showStatus("reconnecting…");
  } else if (state === "fatal") {
    showStatus(message || "connection failed");
  }
}

client = connect({
  url: `${location.protocol === "https:" ? "wss" : "ws"}://${location.host}/ws`,
  token,
  onMessage: handleMessage,
  // `leaderKey` is absent on an older server; setLeader keeps the default
  // rather than leaving the client with no leader at all.
  onHello: (msg) => {
    shortcuts.setLeader(msg.leaderKey);
    if (openOverlayName === "help") fillHelp(overlays.help);
  },
  onBinary: (streamId, bytes) => manager.handleBinary(streamId, bytes),
  onStatus: handleStatus,
});

// --- input ---------------------------------------------------------------

// The accessory row types into the focused pane, like the keyboard does.
// palette/files/help have no chord a phone keyboard can produce, so they get
// buttons here instead — the only entry point to those overlays on iOS.
const keyBytes = { esc: "\x1b", tab: "\t", up: "\x1b[A", down: "\x1b[B",
                   right: "\x1b[C", left: "\x1b[D" };
const overlayButtons = { palette: openPalette, files: openFiles, help: openHelp };
document.getElementById("keys").addEventListener("click", (event) => {
  const key = event.target.dataset?.key;
  if (!key) return;
  if (key === "ctrl") {
    setCtrlLatch(!ctrlLatched);
    return;
  }
  if (overlayButtons[key]) {
    toggleOverlay(key, overlayButtons[key]);
    return;
  }
  manager.sendInput(keyBytes[key]);
  manager.focus(manager.focusedPaneId()); // keep the soft keyboard up
});

let resizeTimer = null;
window.addEventListener("resize", () => {
  clearTimeout(resizeTimer);
  resizeTimer = setTimeout(() => {
    render();   // crossing the collapse threshold remounts; otherwise a no-op
    fitAll();
  }, 150);
});

// --- shortcuts -------------------------------------------------------------
//
// Capture phase on window: this runs before the event reaches xterm's own
// element, and `shortcuts.handle` stops propagation on the keystrokes it
// consumes, so those never reach — and are never typed into — the terminal.
//
// The leader is the only key ever consumed unconditionally. Everything else
// reaches the shell, which is the whole point: the old ctrl+shift+… scheme
// collided with terminal and TUI keys and stole them.
//
// While an overlay is open its own render function owns the keyboard (Esc,
// arrow nav, typing into its filter), so the bindings that act on the layout
// underneath stand down. The overlay toggles stay live, so each overlay can
// be closed by the binding that opened it and the other two swap straight
// across. `literal` is deliberately omitted there: a double leader with an
// overlay up has no focused terminal to type into.
const tabHandlers = {};
for (let n = 1; n <= 9; n += 1) tabHandlers[`tab-${n}`] = () => selectTabByIndex(n - 1);

const overlayHandlers = {
  "palette": () => toggleOverlay("palette", openPalette),
  "files": () => toggleOverlay("files", openFiles),
  "help": () => toggleOverlay("help", openHelp),
};

window.addEventListener("keydown", (event) => {
  if (openOverlayName) {
    shortcuts.handle(event, overlayHandlers);
    return;
  }
  shortcuts.handle(event, {
    ...tabHandlers,
    ...overlayHandlers,
    "new-tab": () => client.send({ type: "create-tab" }),
    "close": closeFocused,
    "next-tab": () => cycleTab(1),
    "prev-tab": () => cycleTab(-1),
    // Unshifted brackets move between panes, shifted between tabs — panes
    // are the more frequent hop, and it matches the cmd+[ / cmd+] most
    // terminals use for exactly this.
    "next-pane": () => cycleFocusedPane(1),
    "prev-pane": () => cycleFocusedPane(-1),
    // The desktop's cmd+d / cmd+shift+d, which the browser reserves for
    // bookmarking. The new pane isn't rendered from here: the server splits
    // and broadcasts `sessions`, and the layout re-renders from that, so the
    // remote and the desktop agree about the tree.
    "split-right": () => splitFocused(true),
    "split-down": () => splitFocused(false),
    // The tmux rule: leader twice types one real leader into the shell.
    "literal": (data) => manager.sendInput(data),
  });
}, true);

// A leader armed and then forgotten — the user tabbed away mid-chord — must
// not eat the first keystroke they type on their return.
window.addEventListener("blur", () => shortcuts.clearPending());
