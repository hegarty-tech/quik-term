// One terminal per visible leaf, each bound to its own multiplexed stream.
//
// Protocol v2 addresses terminal traffic by a one-byte stream id, so a
// single connection can carry every pane of a split tab at once. This module
// owns that mapping: which pane is on which id, which ids are free, which
// pane has focus, and when it is safe to write bytes into a terminal.
//
// Two protocol rules are load-bearing here and are easy to get wrong:
//
//  * The server sends `attached` BEFORE it replays a stream's scrollback
//    ring. Each pane therefore starts *gated* — bytes are dropped — and the
//    ack opens the gate. Gate on the replay instead and the whole scrollback
//    is silently thrown away.
//  * `exited{streamId}` means the server already tore that stream down.
//    Replying with `detach` is a protocol error and the server drops the
//    entire connection, killing every other pane with it. So `exited` frees
//    the id locally and sends nothing.
"use strict";

/** Stream ids run 0..15 (`RemoteMessages.streamId(_:)` rejects anything else). */
export const MAX_STREAMS = 16;

/**
 * A free list of stream ids. Always hands out the lowest free id, so ids
 * released by a tab switch are taken straight back by the next tab.
 *
 * @param {number} [capacity]
 * @returns {{alloc(): ?number, free(id: ?number): void, inUse(): number[]}}
 */
export function createStreamPool(capacity = MAX_STREAMS) {
  const used = new Set();
  return {
    alloc() {
      for (let id = 0; id < capacity; id += 1) {
        if (!used.has(id)) { used.add(id); return id; }
      }
      return null; // caller renders fewer panes rather than reusing a live id
    },
    free(id) {
      if (id !== null && id !== undefined) used.delete(id);
    },
    inUse() { return [...used].sort((a, b) => a - b); },
  };
}

/**
 * @param {object} opts
 * @param {{send(msg: object): void, sendBinary(streamId: number, data: any): void}} opts.client
 *   the protocol.js client.
 * @param {(spec: {paneId: string, element: HTMLElement, cols: number, rows: number}) => object}
 *   opts.createTerminal - builds a terminal for one leaf. The returned object
 *   needs `write`, `reset`, `focus`, `dispose`, `onData(cb)` and `onResize(cb)`.
 * @param {object} [opts.pool] - stream id source; overridable for tests.
 */
export function createPaneManager({ client, createTerminal, pool = createStreamPool() }) {
  /** @type {Map<string, {paneId, streamId: ?number, terminal, element, cols, rows, dead: boolean, gated: boolean}>} */
  const panes = new Map();
  let focusedPaneId = null;

  function byStream(streamId) {
    for (const pane of panes.values()) {
      if (pane.streamId !== null && pane.streamId === streamId) return pane;
    }
    return null;
  }

  function attachPane(pane) {
    // Gate first: `attached` opens it, and only then does the replay land.
    pane.gated = true;
    client.send({
      type: "attach", target: pane.paneId, streamId: pane.streamId,
      cols: pane.cols, rows: pane.rows,
    });
  }

  function releasePane(pane, { detach }) {
    // A pane whose session exited already has no stream server-side; asking
    // to detach it is a protocol error that costs us the connection.
    if (detach && !pane.dead && pane.streamId !== null) {
      client.send({ type: "detach", streamId: pane.streamId });
    }
    pool.free(pane.streamId);
    pane.streamId = null;
    if (pane.terminal.dispose) pane.terminal.dispose();
  }

  /** Sends `data` on `pane`'s stream, if it still has one. */
  function sendFrom(pane, data) {
    if (!pane || pane.dead || pane.streamId === null) return;
    client.sendBinary(pane.streamId, data);
  }

  function setFocus(paneId) {
    const pane = panes.get(paneId);
    if (!pane) return;
    focusedPaneId = paneId;
    if (pane.terminal.focus) pane.terminal.focus();
  }

  /**
   * Reconciles the mounted terminals against the panes that should be
   * visible. Panes that disappeared detach first, so their ids are free
   * before the new tab's attaches go out on the same connection.
   *
   * @param {Array<{paneId: string, element: HTMLElement, cols: number, rows: number}>} specs
   *   the visible leaves, in visual order.
   */
  function show(specs) {
    // A pane handed a *different* element has been re-rendered into fresh
    // DOM: its terminal's nodes are no longer on screen, so it counts as
    // gone and is rebuilt below. Its scrollback comes back with the replay.
    const wanted = new Map(specs.map((s) => [s.paneId, s]));

    for (const [paneId, pane] of [...panes]) {
      const spec = wanted.get(paneId);
      if (spec && spec.element === pane.element) continue;
      releasePane(pane, { detach: true });
      panes.delete(paneId);
    }

    for (const spec of specs) {
      const existing = panes.get(spec.paneId);
      if (existing) {
        // Same pane, re-rendered: keep the stream and the scrollback, and
        // only tell the server if its box actually changed size.
        if (existing.streamId !== null && !existing.dead
            && (existing.cols !== spec.cols || existing.rows !== spec.rows)) {
          existing.cols = spec.cols;
          existing.rows = spec.rows;
          client.send({ type: "resize", streamId: existing.streamId, cols: spec.cols, rows: spec.rows });
        }
        continue;
      }
      const streamId = pool.alloc();
      if (streamId === null) continue; // more panes than stream ids: show what fits

      const terminal = createTerminal(spec);
      // A terminal fits itself to its box when it opens, so its own
      // cols/rows are authoritative — the spec's are the caller's estimate
      // from the box geometry, and are only a fallback.
      const pane = {
        paneId: spec.paneId, streamId, element: spec.element,
        cols: terminal.cols ?? spec.cols, rows: terminal.rows ?? spec.rows,
        dead: false, gated: true, terminal,
      };
      panes.set(spec.paneId, pane);
      if (pane.terminal.onData) pane.terminal.onData((data) => handleData(pane.paneId, data));
      if (pane.terminal.onResize) {
        pane.terminal.onResize(({ cols, rows }) => resize(pane.paneId, cols, rows));
      }
      attachPane(pane);
    }

    if (!panes.has(focusedPaneId)) {
      const first = specs.find((s) => panes.has(s.paneId));
      focusedPaneId = first ? first.paneId : null;
    }
  }

  /**
   * Input from one pane's terminal. A keystroke only reaches a terminal the
   * browser has focused, so a byte arriving from a pane we don't think is
   * focused means our model is stale — follow it rather than dropping input.
   */
  function handleData(paneId, data) {
    const pane = panes.get(paneId);
    if (!pane) return;
    if (focusedPaneId !== paneId) focusedPaneId = paneId;
    sendFrom(pane, data);
  }

  function resize(paneId, cols, rows) {
    const pane = panes.get(paneId);
    if (!pane || pane.dead || pane.streamId === null) return;
    pane.cols = cols;
    pane.rows = rows;
    client.send({ type: "resize", streamId: pane.streamId, cols, rows });
  }

  /** Routes one binary frame to its terminal, unless that pane is gated. */
  function handleBinary(streamId, bytes) {
    const pane = byStream(streamId);
    if (!pane || pane.gated) return;
    pane.terminal.write(bytes);
  }

  /**
   * Handles the control messages that address a stream.
   * @returns {boolean} true if the message belonged to a pane.
   */
  function handleMessage(msg) {
    if (msg.type === "attached") {
      const pane = byStream(msg.streamId);
      if (!pane) return false;
      pane.gated = false; // the replay follows this ack
      return true;
    }
    if (msg.type === "exited") {
      const pane = byStream(msg.streamId);
      if (!pane) return false;
      pane.dead = true;
      pane.gated = false;
      pool.free(pane.streamId); // no detach: the server already closed it
      pane.streamId = null;
      pane.terminal.write("\r\n[session ended]\r\n");
      return true;
    }
    if (msg.type === "error") {
      // Only the codes that end the connection ungate everything, and then
      // only so a final message can be shown. `protocol` (RemoteBroker's
      // protocolError) and `lagging` (RemoteServer's backpressure cap) are
      // both immediately followed by a close, so no `attached` is ever
      // coming for anyone and there is nothing left to order against.
      //
      // Every other code — `not_found` from an attach whose pane vanished,
      // `fs` from the file browser, `not_found` from a stale palette entry —
      // leaves the connection usable and carries no `streamId`, so it says
      // nothing about *which* pane is affected. Ungating on those opened
      // every pane's gate: switching to a two-pane tab whose first pane had
      // vanished ungated the second one before its own `attached` ack, and
      // bytes still in flight from that stream's previous occupant rendered
      // into the fresh terminal. A pane whose attach really did fail stays
      // gated and simply shows nothing — it has no stream to show — until
      // the next `sessions` push re-renders the tab without it.
      if (msg.code === "protocol" || msg.code === "lagging") {
        for (const pane of panes.values()) pane.gated = false;
      }
      return false;
    }
    return false;
  }

  /**
   * Re-attaches every live pane after a reconnect, keeping pane-to-stream
   * assignments so ids stay stable. The old socket's streams died with it,
   * so nothing is detached; each terminal is cleared for its own replay.
   */
  function reattach() {
    for (const pane of panes.values()) {
      if (pane.dead || pane.streamId === null) continue;
      if (pane.terminal.reset) pane.terminal.reset();
      attachPane(pane);
    }
  }

  /** Detaches and disposes everything (page teardown). */
  function clear() {
    for (const pane of panes.values()) releasePane(pane, { detach: true });
    panes.clear();
    focusedPaneId = null;
  }

  return {
    show,
    reattach,
    clear,
    handleBinary,
    handleMessage,
    resize,
    focus: setFocus,
    focusedPaneId: () => focusedPaneId,
    /** Input with no originating terminal (the iOS accessory row). */
    sendInput: (data) => sendFrom(panes.get(focusedPaneId), data),
    /** Snapshot for the caller/tests; not live objects. */
    panes: () => [...panes.values()].map((p) => ({
      paneId: p.paneId, streamId: p.streamId, dead: p.dead, gated: p.gated,
      cols: p.cols, rows: p.rows, terminal: p.terminal,
    })),
  };
}
