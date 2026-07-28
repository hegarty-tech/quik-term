// Static help overlay: the web keyboard bindings, generated straight from
// shortcuts.js's SHORTCUTS table so the two can never drift. Dismissed by
// Esc or by tapping/clicking outside the panel (i.e. on the backdrop `root`
// itself, not a click that started inside the panel).
"use strict";

import { SHORTCUTS, DEFAULT_LEADER, webLabel, leaderLabel } from "./shortcuts.js";
import { focusOverlayRoot } from "./overlay.js";

/**
 * Renders the help panel into `root` (the overlay backdrop element) and
 * wires its own dismissal. Safe to call again on the same `root` — it
 * replaces its previous content rather than appending.
 *
 * @param {HTMLElement} root - the overlay backdrop; must be `.overlay` in
 *   index.html's markup so a click that lands directly on it (not on a
 *   descendant) reads as "outside the panel".
 * @param {{onClose?: () => void, leader?: string}} [handlers] - `leader` is
 *   the configured leader spec (`hello.leaderKey`); the note names it, so a
 *   user who rebound it is not told to press ctrl+b.
 */
export function renderHelp(root, { onClose, leader } = {}) {
  const doc = root.ownerDocument || document;
  const label = leaderLabel(leader ?? DEFAULT_LEADER);

  const panel = doc.createElement("div");
  panel.className = "overlay-panel help-panel";

  const title = doc.createElement("h2");
  title.textContent = "Keyboard shortcuts";
  panel.appendChild(title);

  const note = doc.createElement("p");
  note.className = "help-note";
  note.textContent = `The leader is ${label}. Press it, then one of the keys `
    + `below — nothing else is intercepted. Press it twice to send a literal `
    + `${label} to the shell.`;
  panel.appendChild(note);

  const desktopNote = doc.createElement("p");
  desktopNote.className = "help-note help-desktop-note";
  desktopNote.textContent = "The desktop app's cmd+… equivalents (right) are "
    + "different chords.";
  panel.appendChild(desktopNote);

  const list = doc.createElement("div");
  list.className = "help-list";
  for (const row of SHORTCUTS) {
    const line = doc.createElement("div");
    line.className = "help-row";
    line.dataset.action = row.action;

    const label = doc.createElement("span");
    label.className = "help-label";
    label.textContent = row.label;
    line.appendChild(label);

    const web = doc.createElement("span");
    web.className = "help-chord help-web";
    web.textContent = webLabel(row);
    line.appendChild(web);

    const desktop = doc.createElement("span");
    desktop.className = "help-chord help-desktop";
    desktop.textContent = row.desktop;
    line.appendChild(desktop);

    list.appendChild(line);
  }
  panel.appendChild(list);

  root.replaceChildren(panel);

  // A click that lands on `root` itself (not bubbled up from the panel) is
  // outside the panel by construction, since the panel fills the backdrop's
  // click target only where it visually sits.
  root.onclick = (event) => {
    if (event.target === root && onClose) onClose();
  };
  // Assigned, not addEventListener: this function is called again on the
  // same `root` every time the overlay reopens, and a listener added each
  // time would stack up and fire N times per keystroke.
  root.onkeydown = (event) => {
    if (event.key === "Escape" && onClose) onClose();
  };

  // Without this the overlay is keyboard-dead: a bare <div> backdrop is not
  // focusable, so it never receives keydown at all, focus stays on the
  // xterm helper textarea underneath, and every keystroke — including the
  // Escape meant to dismiss this panel — is typed into the user's shell.
  // Observed in a real browser, not theorised.
  focusOverlayRoot(root);

  return { panel, list };
}
