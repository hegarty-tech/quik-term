// QuikTerm remote client. Protocol: text WS frames = JSON control
// (see RemoteMessages.swift); binary frames = raw terminal bytes.
"use strict";

const token = location.hash.slice(1);
const term = new Terminal({
  fontFamily: "Menlo, monospace", fontSize: 13,
  scrollback: 5000, allowProposedApi: true,
});
const fit = new FitAddon.FitAddon();
term.loadAddon(fit);
term.open(document.getElementById("term"));
term.attachCustomKeyEventHandler(() => true);

let ws = null;
let authFailed = false;     // true after an auth/unauthorized error; blocks retry
let currentTarget = null;   // pane id we are attached to
let desiredTarget = null;   // survives reconnects
let tabs = [];
let retryDelay = 500;

function send(obj) {
  if (ws && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(obj));
}
function sendInput(text) {
  if (ws && ws.readyState === WebSocket.OPEN && currentTarget !== null) {
    ws.send(new TextEncoder().encode(text));
  }
}

term.onResize(({ cols, rows }) => send({ type: "resize", cols, rows }));

function attach(target) {
  desiredTarget = target;
  fit.fit();
  term.reset();
  send({ type: "attach", target, cols: term.cols, rows: term.rows });
}

function renderTabs() {
  const bar = document.getElementById("tabs");
  bar.replaceChildren();
  for (const tab of tabs) {
    for (const pane of tab.panes) {
      const button = document.createElement("button");
      button.className = "tab" + (pane.id === currentTarget ? " active" : "");
      const label = tab.panes.length > 1
        ? `${tab.title}·${pane.name || pane.id}` : tab.title;
      button.textContent = label;
      const close = document.createElement("span");
      close.className = "close";
      close.textContent = "×";
      close.onclick = (event) => {
        event.stopPropagation();
        if (confirm(`Close tab “${tab.title}”?`)) {
          send({ type: "close-tab", target: tab.id });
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
  plus.onclick = () => send({ type: "create-tab" });
  bar.appendChild(plus);
}

function connect() {
  ws = new WebSocket(`${location.protocol === "https:" ? "wss" : "ws"}://${location.host}/ws`);
  ws.binaryType = "arraybuffer";
  ws.onopen = () => {
    document.getElementById("status").style.display = "none";
    retryDelay = 500;
    authFailed = false;
    send({ type: "auth", token });
  };
  ws.onmessage = (event) => {
    if (event.data instanceof ArrayBuffer) {
      term.write(new Uint8Array(event.data));
      return;
    }
    const msg = JSON.parse(event.data);
    if (msg.type === "authed") {
      if (desiredTarget !== undefined) attach(desiredTarget ?? null);
    } else if (msg.type === "sessions") {
      tabs = msg.tabs || [];
      // If our pane vanished (tab closed), fall back to the focused pane.
      const ids = tabs.flatMap(t => t.panes.map(p => p.id));
      if (currentTarget && !ids.includes(currentTarget)) attach(null);
      renderTabs();
    } else if (msg.type === "attached") {
      currentTarget = msg.target === "focused"
        ? (tabs.flatMap(t => t.panes).find(p => p.focused)?.id ?? msg.target)
        : msg.target;
      renderTabs();
    } else if (msg.type === "exited") {
      currentTarget = null;
      term.write("\r\n[session ended]\r\n");
    } else if (msg.type === "error") {
      if (msg.code === "auth" || msg.code === "unauthorized") {
        authFailed = true;
        document.getElementById("status").textContent = "auth failed — check the URL token";
        document.getElementById("status").style.display = "block";
        ws.close();
        return;
      }
      term.write(`\r\n[${msg.code}: ${msg.message}]\r\n`);
    }
  };
  ws.onclose = () => {
    currentTarget = null;
    const status = document.getElementById("status");
    if (authFailed) return; // no retry loop on bad token
    status.textContent = "reconnecting…";
    status.style.display = "block";
    setTimeout(connect, retryDelay);
    retryDelay = Math.min(retryDelay * 2, 10_000);
  };
}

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
connect();
