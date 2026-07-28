// Socket lifecycle for the QuikTerm remote client: connect, authenticate,
// dispatch JSON control frames, frame/unframe binary terminal data with its
// one-byte stream-id prefix, and reconnect with capped exponential backoff.
//
// Protocol (see Sources/QuikTermCore/Remote/RemoteMessages.swift): text WS
// frames are JSON control messages; binary WS frames are a one-byte
// unsigned stream-id prefix followed by raw terminal bytes, in both
// directions.
"use strict";

export const PROTOCOL_VERSION = 2;

const MIN_RETRY_MS = 500;
const MAX_RETRY_MS = 10_000;
const WS_OPEN = 1; // WebSocket.OPEN, hardcoded so this module has no browser-global dependency

/**
 * Opens (and keeps open) a WebSocket connection to the remote server.
 *
 * @param {object} opts
 * @param {string} opts.url - WebSocket URL to connect to.
 * @param {string} opts.token - auth token sent as the first message on open.
 * @param {(msg: object) => void} [opts.onMessage] - parsed JSON control
 *   message, for every type except the ones this module owns (`hello`
 *   version negotiation and auth/unauthorized `error`s never reach the
 *   caller — there is nothing an app layer can usefully do with them).
 * @param {(msg: object) => void} [opts.onHello] - the server's `hello` once
 *   its version has been accepted, for the configuration it carries
 *   (`leaderKey`). Never called for a version mismatch.
 * @param {(streamId: number, bytes: Uint8Array) => void} [opts.onBinary] -
 *   terminal bytes for one stream, with the framing prefix already removed.
 * @param {(status: {state: string, message?: string}) => void} [opts.onStatus] -
 *   connection lifecycle notifications. `state` is one of "open",
 *   "reconnecting", "closed", or "fatal" (auth failure or protocol version
 *   mismatch — retries stop and reconnecting will not help).
 * @param {(url: string) => WebSocket} [opts.wsFactory] - constructs the
 *   underlying socket; overridable so tests can inject a fake one. Defaults
 *   to the global `WebSocket`.
 * @returns {{send(obj: object): void, sendBinary(streamId: number, bytes: Uint8Array|string): void, close(): void}}
 */
export function connect({ url, token, onMessage, onHello, onBinary, onStatus, wsFactory }) {
  const makeSocket = wsFactory || ((u) => new WebSocket(u));

  let ws = null;
  // True after an auth/unauthorized error or a protocol version mismatch.
  // Both are terminal: the token or the client build is wrong, and no
  // amount of reconnecting fixes either, so this blocks further retries.
  let authFailed = false;
  let closedByCaller = false;
  let retryDelay = MIN_RETRY_MS;
  let retryTimer = null;

  function emitStatus(state, message) {
    if (onStatus) onStatus({ state, message });
  }

  function send(obj) {
    if (ws && ws.readyState === WS_OPEN) ws.send(JSON.stringify(obj));
  }

  function sendBinary(streamId, bytes) {
    if (!(ws && ws.readyState === WS_OPEN)) return;
    const payload = bytes instanceof Uint8Array ? bytes : new TextEncoder().encode(bytes);
    const frame = new Uint8Array(payload.length + 1);
    frame[0] = streamId & 0xff;
    frame.set(payload, 1);
    ws.send(frame);
  }

  function handleBinaryFrame(data) {
    const frame = new Uint8Array(data);
    if (frame.length < 1) return; // malformed: no stream-id prefix
    if (onBinary) onBinary(frame[0], frame.subarray(1));
  }

  function handleTextFrame(text) {
    let msg;
    try {
      msg = JSON.parse(text);
    } catch {
      return;
    }
    if (msg.type === "hello") {
      if (msg.version !== PROTOCOL_VERSION) {
        authFailed = true; // reuse the no-retry path: reconnecting won't help
        emitStatus(
          "fatal",
          `unsupported server protocol v${msg.version} (client speaks v${PROTOCOL_VERSION}) — reload this page`
        );
        ws.close();
        return;
      }
      // Version negotiation is this module's business, but `hello` also
      // carries app-level configuration (`leaderKey`), so a *matching* hello
      // goes to its own callback rather than into the general message
      // stream — the app layer has nothing to say about the version.
      if (onHello) onHello(msg);
      return;
    }
    if (msg.type === "error" && (msg.code === "auth" || msg.code === "unauthorized")) {
      authFailed = true;
      emitStatus("fatal", "auth failed — check the URL token");
      ws.close();
      return;
    }
    if (onMessage) onMessage(msg);
  }

  function open() {
    ws = makeSocket(url);
    ws.binaryType = "arraybuffer";

    ws.onopen = () => {
      retryDelay = MIN_RETRY_MS;
      authFailed = false;
      emitStatus("open");
      send({ type: "auth", token });
    };

    ws.onmessage = (event) => {
      if (event.data instanceof ArrayBuffer) {
        handleBinaryFrame(event.data);
        return;
      }
      handleTextFrame(event.data);
    };

    ws.onclose = () => {
      emitStatus(authFailed ? "fatal" : "closed");
      if (authFailed || closedByCaller) return; // no retry loop on a bad token/version
      emitStatus("reconnecting");
      retryTimer = setTimeout(open, retryDelay);
      retryDelay = Math.min(retryDelay * 2, MAX_RETRY_MS);
    };
  }

  open();

  function close() {
    closedByCaller = true;
    if (retryTimer) clearTimeout(retryTimer);
    if (ws) ws.close();
  }

  return { send, sendBinary, close };
}

/**
 * Reads the auth token from the URL fragment on first load, or from
 * sessionStorage on a same-tab reload, then scrubs it from the URL.
 *
 * The token is only ever in the URL fragment, so it never reaches the wire
 * — but left in `location` it also lands in the address bar, in history, in
 * iOS Safari's iCloud-synced open tabs, and in any bookmark, indefinitely.
 * Moving it to sessionStorage (which survives a same-tab reload, so the
 * page still authenticates after the scrub) and dropping it from the URL
 * closes that hole.
 *
 * @param {{hash: string, pathname: string}} [loc] - defaults to `window.location`.
 * @param {Storage} [storage] - defaults to `window.sessionStorage`.
 * @param {{replaceState: Function}} [history] - defaults to `window.history`.
 * @returns {string} the token, or "" if none was found anywhere.
 */
export function readToken(loc, storage, history) {
  loc = loc || window.location;
  storage = storage || window.sessionStorage;
  history = history || window.history;
  const token = loc.hash.slice(1) || storage.getItem("qt-token") || "";
  storage.setItem("qt-token", token);
  history.replaceState(null, "", loc.pathname);
  return token;
}
