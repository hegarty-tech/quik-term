// File browser overlay: lists a directory via `fs-list`, `cd`s the focused
// pane's stream into a folder or opens a file on the Mac. There is
// deliberately no client-side path allow-list to enforce — see
// RemoteMessages.swift / the design doc's Filesystem API — this module's
// job is just to turn `fs-listing` into rows and a keystroke/tap into the
// right `fs-cd`/`fs-list`/`fs-open` message.
"use strict";

import { focusOverlayRoot } from "./overlay.js";

/**
 * Directories first, then case-insensitive by name — matches the desktop
 * tree (and what the server already sends, but sorting again here keeps
 * this module correct even if fed something else, e.g. in tests).
 *
 * @param {Array<{name:string, dir:boolean}>} entries
 */
export function sortEntries(entries) {
  return [...entries].sort((a, b) => {
    if (!!a.dir !== !!b.dir) return a.dir ? -1 : 1;
    return a.name.localeCompare(b.name, undefined, { sensitivity: "base" });
  });
}

/** Joins a directory and a child name into an absolute path. */
export function joinPath(base, name) {
  if (!base || base === "/") return `/${name}`;
  return base.endsWith("/") ? `${base}${name}` : `${base}/${name}`;
}

/**
 * Flattens an `fs-listing` into the rows the overlay draws and navigates,
 * in order: a synthetic ".." row first (only when the listing has a
 * parent), then every entry, directories before files.
 *
 * @param {?{path:string, parent:?string, entries:Array<{name,dir}>}} listing
 * @returns {Array<{kind:"up"|"dir"|"file", name?:string}>}
 */
export function buildRows(listing) {
  const rows = [];
  if (listing && listing.parent) rows.push({ kind: "up" });
  for (const entry of sortEntries((listing && listing.entries) || [])) {
    rows.push({ kind: entry.dir ? "dir" : "file", name: entry.name });
  }
  return rows;
}

/**
 * Resolves the message that activating a `dir`/`file` row sends — pure, so
 * it's testable without a DOM. The ".." row has no message of its own
 * (see `parentListMessage`): it re-roots the listing, it doesn't `cd`.
 *
 * @param {{kind:string, name?:string}} row
 * @param {{path:string, streamId?: ?number}} ctx - `path` is the
 *   currently-listed directory; `streamId` is the focused pane's live
 *   stream id, required for `dir` (an out-of-range/unattached streamId on
 *   `fs-cd` is a protocol error and disconnects the client — callers must
 *   resolve a real one or not call this for a `dir` row at all).
 * @returns {?object}
 */
export function activateMessage(row, { path, streamId } = {}) {
  if (!row) return null;
  if (row.kind === "dir") return { type: "fs-cd", streamId, path: joinPath(path, row.name) };
  if (row.kind === "file") return { type: "fs-open", path: joinPath(path, row.name) };
  return null;
}

/** The `fs-list` message that re-roots the browser at its parent, or null at the fs root. */
export function parentListMessage(listing) {
  if (!listing || !listing.parent) return null;
  return { type: "fs-list", path: listing.parent };
}

function clampIndex(index, length) {
  if (length <= 0) return -1;
  return Math.min(Math.max(index, 0), length - 1);
}

/**
 * Renders the file browser into `root` (the overlay backdrop) and wires its
 * own navigation and dismissal. Safe to call again on the same `root`.
 *
 * @param {HTMLElement} root
 * @param {{listing?: ?object, selectedIndex?: number, error?: ?string}} [state]
 * @param {{onSelectIndex?: (index:number)=>void, onActivate?: (row:object)=>void,
 *   onUp?: ()=>void, onClose?: ()=>void}} [handlers]
 */
export function renderFiles(root, state = {}, handlers = {}) {
  const doc = root.ownerDocument || document;
  const listing = state.listing || null;
  const rows = buildRows(listing);
  const selectedIndex = clampIndex(state.selectedIndex ?? 0, rows.length);

  const panel = doc.createElement("div");
  panel.className = "overlay-panel files-panel";

  const title = doc.createElement("h2");
  title.textContent = "Files";
  panel.appendChild(title);

  const pathEl = doc.createElement("div");
  pathEl.className = "files-path";
  pathEl.textContent = (listing && listing.path) || "";
  panel.appendChild(pathEl);

  if (state.error) {
    const err = doc.createElement("div");
    err.className = "files-error";
    err.textContent = state.error;
    panel.appendChild(err);
  }

  function activate(row, index) {
    if (!row) return;
    if (handlers.onSelectIndex) handlers.onSelectIndex(index);
    if (row.kind === "up") { if (handlers.onUp) handlers.onUp(); }
    else if (handlers.onActivate) handlers.onActivate(row);
  }

  const list = doc.createElement("div");
  list.className = "files-list";
  rows.forEach((row, index) => {
    const rowEl = doc.createElement("div");
    rowEl.className = index === selectedIndex ? "files-row selected" : "files-row";
    rowEl.dataset.index = String(index);
    rowEl.dataset.kind = row.kind;
    if (row.kind === "up") {
      rowEl.textContent = "..";
    } else {
      rowEl.dataset.name = row.name;
      rowEl.textContent = row.kind === "dir" ? `${row.name}/` : row.name;
    }
    rowEl.onclick = () => activate(row, index);
    list.appendChild(rowEl);
  });
  if (rows.length === 0) {
    const empty = doc.createElement("div");
    empty.className = "files-empty";
    empty.textContent = listing ? "Empty directory." : "Loading…";
    list.appendChild(empty);
  }
  panel.appendChild(list);

  root.replaceChildren(panel);
  root.onclick = (event) => {
    if (event.target === root && handlers.onClose) handlers.onClose();
  };
  // Assigned, not addEventListener: this runs again on the same `root` for
  // every arrow keypress (each one re-renders), and a listener added per
  // render would stack up and move the selection several rows at a time.
  root.onkeydown = (event) => {
    if (event.key === "Escape") {
      if (handlers.onClose) handlers.onClose();
      return;
    }
    // cmd+up re-roots at the parent directory, same as activating "..".
    if (event.key === "ArrowUp" && event.metaKey) {
      if (listing && listing.parent && handlers.onUp) handlers.onUp();
      if (event.preventDefault) event.preventDefault();
      return;
    }
    if (event.key === "ArrowDown") {
      if (handlers.onSelectIndex) handlers.onSelectIndex(clampIndex(selectedIndex + 1, rows.length));
      if (event.preventDefault) event.preventDefault();
    } else if (event.key === "ArrowUp") {
      if (handlers.onSelectIndex) handlers.onSelectIndex(clampIndex(selectedIndex - 1, rows.length));
      if (event.preventDefault) event.preventDefault();
    } else if (event.key === "Enter") {
      activate(rows[selectedIndex], selectedIndex);
    }
  };

  // The backdrop is not focusable by default, so without this the handler
  // above never runs and arrow keys/Enter/Escape go to the shell instead.
  focusOverlayRoot(root);

  return { panel, list };
}
