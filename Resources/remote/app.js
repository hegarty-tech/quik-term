// QuikTerm remote client: DOM wiring only. Socket lifecycle, auth,
// reconnect and framing live in protocol.js; the `sessions` model lives in
// state.js. See RemoteMessages.swift for the wire protocol.
"use strict";

import { connect, readToken } from "./protocol.js";
import { parseSessions } from "./state.js";

// Task 7 is a pure refactor: the visible UI is unchanged from the v1
// client — a flat tab strip and a single attached pane. Protocol v2
// multiplexes several streams per connection, but this client only ever
// uses one, fixed at id 0; splits/multi-stream rendering are later tasks.
const STREAM_ID = 0;

const token = readToken();

const term = new Terminal({
  fontFamily: "Menlo, monospace", fontSize: 13,
  scrollback: 5000, allowProposedApi: true,
});
const fit = new FitAddon.FitAddon();
term.loadAddon(fit);
term.open(document.getElementById("term"));
term.attachCustomKeyEventHandler(() => true);

let currentTarget = null;   // pane id we are attached to
let desiredTarget = null;   // survives reconnects
let tabs = [];
// Set by attach(), cleared on the "attached" reply. Binary frames that
// arrive in between belong to the PREVIOUS session — they were already in
// flight when we asked to switch — and writing them into the terminal we
// just reset() leaves garbage on top of the new pane's prompt. The server
// deliberately sends "attached" before replaying scrollback, so this gate
// opens in time to render the replay.
let awaitingAttach = false;

const statusEl = document.getElementById("status");

function showStatus(text) {
  statusEl.textContent = text;
  statusEl.style.display = "block";
}
function hideStatus() {
  statusEl.style.display = "none";
}

function attach(target) {
  desiredTarget = target;
  awaitingAttach = true;
  fit.fit();
  term.reset();
  client.send({ type: "attach", target, streamId: STREAM_ID, cols: term.cols, rows: term.rows });
}

function renderTabs() {
  const bar = document.getElementById("tabs");
  bar.replaceChildren();
  for (const tab of tabs) {
    for (const pane of tab.panes) {
      const button = document.createElement("button");
      button.className = "tab" + (pane.id === currentTarget ? " active" : "");
      const label = tab.panes.length > 1 ? `${tab.title}·${pane.title}` : tab.title;
      button.textContent = label;
      const close = document.createElement("span");
      close.className = "close";
      close.textContent = "×";
      close.onclick = (event) => {
        event.stopPropagation();
        if (confirm(`Close tab "${tab.title}"?`)) {
          client.send({ type: "close-tab", target: tab.id });
        }
      };
      button.appendChild(close);
      button.onclick = () => attach(pane.id);
      bar.appendChild(button);
    }
  }
  const plus = document.createElement("button");
  plus.className = "tab";
  plus.textContent = "+";
  plus.onclick = () => client.send({ type: "create-tab" });
  bar.appendChild(plus);
}

function handleMessage(msg) {
  if (msg.type === "authed") {
    attach(desiredTarget);
  } else if (msg.type === "sessions") {
    tabs = parseSessions(msg).tabs;
    // If our pane vanished (tab closed), fall back to the focused pane.
    const ids = tabs.flatMap((t) => t.panes.map((p) => p.id));
    if (currentTarget && !ids.includes(currentTarget)) attach(null);
    renderTabs();
  } else if (msg.type === "attached") {
    awaitingAttach = false;
    currentTarget = msg.target === "focused"
      ? (tabs.flatMap((t) => t.panes).find((p) => p.focused)?.id ?? msg.target)
      : msg.target;
    renderTabs();
  } else if (msg.type === "exited") {
    currentTarget = null;
    term.write("\r\n[session ended]\r\n");
  } else if (msg.type === "error") {
    // auth/unauthorized and hello-version errors are handled inside
    // protocol.js and never reach here.
    // An attach that failed gets no "attached" reply, so clear the gate
    // here too — otherwise output stays suppressed until the next attach.
    awaitingAttach = false;
    term.write(`\r\n[${msg.code}: ${msg.message}]\r\n`);
  }
}

function handleBinary(streamId, bytes) {
  if (streamId !== STREAM_ID) return;
  if (awaitingAttach) return; // stale output from the pane we just left
  term.write(bytes);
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

const client = connect({
  url: `${location.protocol === "https:" ? "wss" : "ws"}://${location.host}/ws`,
  token,
  onMessage: handleMessage,
  onBinary: handleBinary,
  onStatus: handleStatus,
});

function sendInput(text) {
  if (currentTarget !== null) client.sendBinary(STREAM_ID, text);
}

term.onResize(({ cols, rows }) => client.send({ type: "resize", streamId: STREAM_ID, cols, rows }));

// Copy-on-select, matching QuikTerm (needs HTTPS or localhost).
term.onSelectionChange(() => {
  const selection = term.getSelection();
  if (selection && navigator.clipboard) {
    navigator.clipboard.writeText(selection).catch(() => {});
  }
});

// iOS accessory row. ctrl latches for exactly one following key.
let ctrlLatched = false;
const keyBytes = { esc: "\x1b", tab: "\t", up: "\x1b[A", down: "\x1b[B",
                   right: "\x1b[C", left: "\x1b[D" };
document.getElementById("keys").addEventListener("click", (event) => {
  const key = event.target.dataset?.key;
  if (!key) return;
  if (key === "ctrl") {
    ctrlLatched = !ctrlLatched;
    document.getElementById("ctrlKey").classList.toggle("latched", ctrlLatched);
    return;
  }
  sendInput(keyBytes[key]);
  term.focus();
});

term.onData((data) => {
  if (ctrlLatched && data.length === 1) {
    ctrlLatched = false;
    document.getElementById("ctrlKey").classList.remove("latched");
    const code = data.toUpperCase().charCodeAt(0);
    if (code >= 64 && code <= 95) { sendInput(String.fromCharCode(code & 31)); return; }
  }
  sendInput(data);
});

let resizeTimer = null;
window.addEventListener("resize", () => {
  clearTimeout(resizeTimer);
  resizeTimer = setTimeout(() => fit.fit(), 150);
});

fit.fit();
