// A tmux-style leader key for the remote client, and the single source of
// truth for what each binding does. help.js renders straight off SHORTCUTS
// below, so the bindings shown to the user and the ones actually wired up
// can never drift.
//
// Why a leader at all: the previous scheme bound ctrl+shift+T/W/1..9/Tab/]/P/F/H
// and intercepted every one of them. Those are keys the shell and TUIs want
// — the client was stealing keystrokes out from under the thing the user
// came here to type into. The rule now is the tmux rule:
//
//   * The leader (default ctrl+b, overridable by `hello.leaderKey`) is the
//     ONLY keystroke this module ever intercepts.
//   * Press it, then one key. A bound key runs its action and is consumed;
//     an unbound key is passed straight through to the terminal *and*
//     disarms the leader, so a mistyped chord costs nothing.
//   * Press the leader twice and a literal leader byte goes to the shell —
//     which is how the user types ctrl+b into their own tmux.
//   * Pending state expires after LEADER_TIMEOUT_MS and is cleared on blur,
//     so a stray leader press can never swallow a real keystroke later on.
//
// The leader itself is matched on `event.code` (the physical key), not
// `event.key`: with modifiers held, `key` reflects the produced character
// and would make the leader layout-dependent. The key *after* the leader is
// matched on `event.key`, because there the character is the point — "?" is
// shift+/ on a US layout and Slash on a German one.
"use strict";

/** The leader used when the server doesn't say otherwise. */
export const DEFAULT_LEADER = "ctrl+b";

/** How long a pending leader stays armed before it is forgotten. */
export const LEADER_TIMEOUT_MS = 2000;

/**
 * The leader binding table. Each row is both a dispatch source (`keys`,
 * consulted by `matchBinding`) and the display source for help.js.
 *
 * The digit row is a single entry here — one line in the help overlay — but
 * `matchBinding` expands it to a concrete `tab-1`..`tab-9` action.
 */
// Keys mirror QuikTerm's own desktop mnemonics rather than tmux's window
// keys: `t` for a new tab like cmd+t, `p` for the palette like cmd+shift+p,
// `[`/`]` for the tab either side. The first release copied tmux (`c`/`n`/`p`
// with the palette pushed onto a spare `,`), which meant the two halves of the
// same app disagreed about what `p` meant. `c`, `n` and `,` still work as
// unadvertised aliases so that muscle memory isn't punished; they are absent
// from `display`, so help lists one key per action.
//
// `exact: true` marks a row whose key is case-significant — `d` and `D` are
// different splits, and `matchBinding` lowercases everything else.
export const SHORTCUTS = [
  { action: "new-tab",     display: "t",     keys: ["t", "c"], label: "New tab",        desktop: "cmd+t" },
  { action: "close",       display: "x",     keys: ["x"], label: "Close pane/tab",      desktop: "cmd+w" },
  { action: "tab",         display: "1..9",  keys: ["1", "2", "3", "4", "5", "6", "7", "8", "9"],
    label: "Tab 1..9", desktop: "cmd+1..9", expand: (key) => `tab-${key}` },
  { action: "next-tab",    display: "}",     keys: ["}", "n"], label: "Next tab",       desktop: "ctrl+tab" },
  { action: "prev-tab",    display: "{",     keys: ["{"], label: "Previous tab",        desktop: "ctrl+shift+tab" },
  { action: "next-pane",   display: "]",     keys: ["]", "o"], label: "Next pane",      desktop: "—" },
  { action: "prev-pane",   display: "[",     keys: ["["], label: "Previous pane",       desktop: "—" },
  { action: "split-right", display: "d",     keys: ["d"], label: "Split right",         desktop: "cmd+d", exact: true },
  { action: "split-down",  display: "D",     keys: ["D"], label: "Split down",          desktop: "cmd+shift+d", exact: true },
  { action: "palette",     display: "p",     keys: ["p", ","], label: "Palette",        desktop: "cmd+shift+p" },
  { action: "files",       display: "f",     keys: ["f"], label: "File browser",        desktop: "cmd+shift+f" },
  { action: "help",        display: "?",     keys: ["?"], label: "Help",                desktop: "cmd+h" },
];

/**
 * How a row is written in the help overlay. Derived rather than stored so a
 * row's display key and its real key can't disagree.
 *
 * @param {{display: string}} row - a SHORTCUTS entry.
 * @returns {string} e.g. "leader then c".
 */
export function webLabel(row) {
  return `leader then ${row.display}`;
}

// --- leader specs ----------------------------------------------------------

const MODIFIER_ALIASES = {
  ctrl: "ctrl", control: "ctrl", ctl: "ctrl",
  shift: "shift",
  alt: "alt", option: "alt", opt: "alt",
  meta: "meta", cmd: "meta", command: "meta", super: "meta", win: "meta",
};

/** Punctuation and named keys to their `KeyboardEvent.code`. */
const KEY_CODES = {
  space: "Space", tab: "Tab", enter: "Enter", escape: "Escape", esc: "Escape",
  "[": "BracketLeft", "]": "BracketRight", ",": "Comma", ".": "Period",
  ";": "Semicolon", "'": "Quote", "`": "Backquote", "\\": "Backslash",
  "-": "Minus", "=": "Equal", "/": "Slash",
};

/** Codes for keys that produce no character; see `handle`. */
const MODIFIER_CODES = /^(Control|Shift|Alt|Meta|OS)(Left|Right)?$/;
const MODIFIER_KEYS = new Set(["Control", "Shift", "Alt", "Meta", "AltGraph", "OS"]);

/**
 * Parses a leader spec such as "ctrl+b" into something matchable.
 *
 * @param {*} spec - a string like "ctrl+b"; anything else yields null.
 * @returns {?{ctrl: boolean, shift: boolean, alt: boolean, meta: boolean,
 *   code: string, key: string, label: string}} null when the spec names no
 *   key this client can match, so the caller can fall back.
 */
export function parseLeader(spec) {
  if (typeof spec !== "string") return null;
  const parts = spec.split("+").map((p) => p.trim().toLowerCase()).filter((p) => p !== "");
  if (parts.length === 0) return null;

  const mods = { ctrl: false, shift: false, alt: false, meta: false };
  let key = null;
  for (const part of parts) {
    const mod = MODIFIER_ALIASES[part];
    // "+" as the key itself would arrive as an empty part and is filtered
    // above; every non-modifier part is a key candidate, and more than one
    // means the spec is nonsense.
    if (mod) { mods[mod] = true; continue; }
    if (key !== null) return null;
    key = part;
  }
  if (key === null) return null;

  let code = null;
  if (/^[a-z]$/.test(key)) code = `Key${key.toUpperCase()}`;
  else if (/^[0-9]$/.test(key)) code = `Digit${key}`;
  else if (Object.prototype.hasOwnProperty.call(KEY_CODES, key)) code = KEY_CODES[key];
  if (!code) return null;

  const label = [
    mods.ctrl && "ctrl", mods.alt && "alt", mods.shift && "shift", mods.meta && "cmd", key,
  ].filter(Boolean).join("+");
  return { ...mods, code, key, label };
}

function parseLeaderOrDefault(spec) {
  return parseLeader(spec) || parseLeader(DEFAULT_LEADER);
}

/**
 * @param {*} spec
 * @returns {string} the spec written the way the help overlay shows it,
 *   falling back to the default leader when `spec` is unusable.
 */
export function leaderLabel(spec) {
  return parseLeaderOrDefault(spec).label;
}

/** The handful of ctrl+punctuation combinations that have a control byte. */
const CTRL_PUNCTUATION = { "[": "\x1b", "\\": "\x1c", "]": "\x1d", "/": "\x1f", "-": "\x1f" };

/**
 * The bytes the terminal would have received had the client not intercepted
 * the leader — what a double press sends through, tmux style.
 *
 * @param {*} spec
 * @returns {string} the character(s) to write to the pty.
 */
export function leaderBytes(spec) {
  const leader = parseLeaderOrDefault(spec);
  let out = leader.key;
  if (leader.ctrl) {
    if (/^[a-z]$/.test(leader.key)) {
      out = String.fromCharCode(leader.key.toUpperCase().charCodeAt(0) & 31);
    } else if (leader.key === "space") {
      out = "\x00";
    } else if (Object.prototype.hasOwnProperty.call(CTRL_PUNCTUATION, leader.key)) {
      out = CTRL_PUNCTUATION[leader.key];
    }
  } else if (leader.key === "space") {
    out = " ";
  }
  // Alt is sent as an ESC prefix, which is what every terminal emulator does.
  return leader.alt ? `\x1b${out}` : out;
}

// --- matching --------------------------------------------------------------

/**
 * Maps the key pressed *after* the leader to an action.
 *
 * A key carrying ctrl, alt or meta is deliberately not a binding: those
 * belong to the shell, and treating `leader` then `ctrl+c` as "new tab"
 * would be exactly the keystroke theft this scheme exists to stop. Shift is
 * allowed, since "?" is shift+/ on a US layout.
 *
 * @param {{key?: string, ctrlKey?: boolean, altKey?: boolean, metaKey?: boolean}} event
 * @returns {?string} the concrete action — `tab-1`..`tab-9` for the digit
 *   row, otherwise the row's `action` — or null if nothing matched.
 */
export function matchBinding(event) {
  if (!event || event.ctrlKey || event.altKey || event.metaKey) return null;
  const raw = typeof event.key === "string" ? event.key : "";
  if (raw.length !== 1) return null; // "Enter", "ArrowUp", …: not a binding
  // Case-significant rows first, against the character as typed: `D` would
  // otherwise lowercase to `d` and both splits would collapse onto one key.
  for (const row of SHORTCUTS) {
    if (row.exact && row.keys.includes(raw)) return row.action;
  }
  const key = raw.toLowerCase();
  for (const row of SHORTCUTS) {
    if (row.exact) continue;
    if (row.keys.includes(key)) return row.expand ? row.expand(key) : row.action;
  }
  return null;
}

function isModifierOnly(event) {
  return MODIFIER_KEYS.has(event.key) || MODIFIER_CODES.test(event.code || "");
}

function consume(event) {
  if (typeof event.preventDefault === "function") event.preventDefault();
  if (typeof event.stopPropagation === "function") event.stopPropagation();
}

/**
 * Builds the stateful leader handler. One per page; `handle` is meant to be
 * wired to a capture-phase `keydown` listener on `window`, which runs before
 * the event reaches xterm's own element.
 *
 * @param {{leaderKey?: string, timeoutMs?: number, now?: () => number}} [opts]
 *   `now` is injectable so the timeout can be tested without real time.
 * @returns {{handle: (event: object, handlers?: object) => boolean,
 *   pending: () => boolean, clearPending: () => void,
 *   setLeader: (spec: *) => void, leaderLabel: () => string,
 *   leaderBytes: () => string}}
 */
export function createShortcuts(opts = {}) {
  const timeoutMs = opts.timeoutMs ?? LEADER_TIMEOUT_MS;
  const now = opts.now || (() => Date.now());
  let leader = parseLeaderOrDefault(opts.leaderKey);
  // Timestamp of the leader press that armed us, or null. Expiry is checked
  // on read rather than driven by a timer: the only thing a pending leader
  // affects is the *next* keystroke, so there is nothing for a timer to do
  // that reading the clock at that moment doesn't already do.
  let armedAt = null;

  function pending() {
    if (armedAt === null) return false;
    if (now() - armedAt > timeoutMs) {
      armedAt = null;
      return false;
    }
    return true;
  }

  function clearPending() { armedAt = null; }

  function isLeader(event) {
    return (event.code || "") === leader.code
      && !!event.ctrlKey === leader.ctrl
      && !!event.shiftKey === leader.shift
      && !!event.altKey === leader.alt
      && !!event.metaKey === leader.meta;
  }

  /**
   * @param {object} event - a KeyboardEvent, or anything shaped like one.
   * @param {Object<string, Function>} [handlers] - keyed by action name, plus
   *   `literal(data)` for the double-leader passthrough.
   * @returns {boolean} true if the event was consumed. False means the
   *   terminal must see it — including the key after an unmatched leader.
   */
  function handle(event, handlers) {
    if (!event) return false;
    // A modifier keydown fires *before* the key it modifies, so ctrl+b emits
    // a `Control` keydown of its own. Letting that reach the state machine
    // would clear a pending leader before its partner ever arrived, and the
    // double-leader pair could never complete.
    if (isModifierOnly(event)) return false;

    const wasPending = pending();
    clearPending();

    if (isLeader(event)) {
      consume(event);
      if (event.repeat) {
        // A held leader repeats; neither re-arming nor emitting a stream of
        // literals is what the user meant, so restore and do nothing.
        if (wasPending) armedAt = now();
        return true;
      }
      if (wasPending) {
        const send = handlers && handlers.literal;
        if (send) send(leaderBytes(leader.label));
      } else {
        armedAt = now();
      }
      return true;
    }

    if (!wasPending) return false; // the terminal's keystroke, untouched

    const action = matchBinding(event);
    if (!action) return false; // unbound: passes through, and we are disarmed
    consume(event);
    const handler = handlers && handlers[action];
    if (handler) handler(event);
    return true;
  }

  return {
    handle,
    pending,
    clearPending,
    setLeader(spec) {
      leader = parseLeaderOrDefault(spec);
      clearPending(); // a half-typed chord against the old leader is meaningless
    },
    leaderLabel: () => leader.label,
    leaderBytes: () => leaderBytes(leader.label),
  };
}
