// Focus plumbing shared by the three overlays (help, palette, files).
//
// Why this exists: each overlay renders into a bare `<div class="overlay">`
// backdrop and wires its keyboard handling onto that element. A `<div>` with
// no `tabindex` cannot hold focus, so *none* of those handlers ever fired in
// a real browser — focus stayed on the xterm helper textarea underneath, and
// every keystroke aimed at an overlay (the palette filter, arrow-key row
// navigation, Enter to run, even the Escape meant to dismiss it) was typed
// straight into the user's shell instead. Verified against a live instance,
// where `ctrl+shift+P` followed by `r` left the filter empty and put `r` on
// the shell's prompt.
//
// So: every overlay must make its backdrop focusable and take focus on open,
// and `app.js` hands focus back to the active pane on close.
"use strict";

/**
 * Makes `root` focusable (if it isn't already) and focuses it, so keydown
 * handlers bound to it actually receive events.
 *
 * `tabindex="-1"` — programmatically focusable, but skipped by Tab, so the
 * backdrop never becomes a tab stop of its own.
 *
 * @param {HTMLElement} root the overlay backdrop.
 */
export function focusOverlayRoot(root) {
  if (!root) return;
  // Key off the ATTRIBUTE, never the property. A `<div>` with no `tabindex`
  // still reports `el.tabIndex === -1` in Chrome while being completely
  // unfocusable, so a "looks like -1 already, nothing to do" check leaves
  // the overlay exactly as broken as before — which is what happened on the
  // first attempt at this fix, caught by re-running the live check.
  const declared = typeof root.hasAttribute === "function"
    && root.hasAttribute("tabindex");
  if (!declared) root.tabIndex = -1;
  if (typeof root.focus === "function") root.focus();
}

/**
 * Focuses a text field and places its caret.
 *
 * The palette re-renders its whole panel on every keystroke, which destroys
 * and rebuilds the `<input>`, so focus and caret have to be re-applied each
 * time or typing stops after one character. `caret` is the offset captured
 * from the outgoing field; `null` means "end of the value", which is where a
 * caret belongs on a freshly-opened filter.
 *
 * @param {HTMLElement} field
 * @param {?number} [caret]
 */
export function focusField(field, caret = null) {
  if (!field || typeof field.focus !== "function") return;
  field.focus();
  const at = caret == null ? String(field.value || "").length : caret;
  if (typeof field.setSelectionRange === "function") {
    // Throws on input types that don't support selection; the focus above is
    // the part that matters, so a caret we can't place is not an error.
    try { field.setSelectionRange(at, at); } catch { /* not a text input */ }
  }
}

/**
 * The caret offset of `field`, but only if it is the element currently
 * holding focus — a field the user isn't typing in has no caret worth
 * preserving across a re-render.
 *
 * @param {?HTMLElement} field
 * @param {?HTMLElement} activeElement
 * @returns {?number}
 */
export function caretOf(field, activeElement) {
  if (!field || field !== activeElement) return null;
  const at = field.selectionStart;
  return typeof at === "number" ? at : null;
}
