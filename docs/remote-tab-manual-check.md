# Remote tabs — manual verification checklist

Everything below needs a running app, which is why it was left to you. All of
it is UI appearance, keyboard handling, the real Keychain, or a genuine
two-machine round trip — the things `swift test` structurally cannot reach.
The rest of the feature is covered by 1071 passing tests.

## Before you start

Per your own operational notes, the safe swap is:

    make app                                    # builds into build/
    osascript -e 'tell application "QuikTerm" to quit'   # then poll pgrep
    rm -rf /Applications/QuikTerm.app
    ditto build/QuikTerm.app /Applications/QuikTerm.app  # ditto, not cp -R
    open -a QuikTerm

Your tabs restore, but the shells inside them are new — any Claude Code
sessions in those panes are lost. Worth finishing anything mid-flight first.

You need a second Mac running this same build with `[remote] enabled = true`
in its `~/.config/quik-term/config.toml`, reachable over your tailnet.

## 1. Pairing (never once exercised against the real Keychain)

Every test to date used an in-memory Keychain double. This is the first real
`SecItemAdd`/`SecItemUpdate`.

- [ ] ⌘⇧P → "Add Remote Tab". The action appears in the desktop palette.
- [ ] Pick "Add peer…". Paste the peer's **Copy Remote URL** output into the
      address field with the **token field left empty** — the URL carries a
      `#token=` fragment and should be split out of it automatically.
- [ ] Pair a second time with the same origin. It should be **refused as a
      duplicate** and re-present the existing peer, not silently append.
- [ ] Quit and relaunch. The peer is still listed and still authenticates —
      this is what proves the Keychain write actually landed
      (`ThisDeviceOnly`, `AfterFirstUnlock`).
- [ ] Delete a peer from the picker; confirm it disappears and its token is
      no longer used.

## 2. Picker layout and keyboard (hand-rolled frames, never once drawn)

`PeerPickerView.layout()` computes every frame by hand and has never been
rendered. Look for overflow, clipping and centering, not polish.

- [ ] Overlay is legible: box width, the status line above the list, and the
      three form rows not overflowing their box.
- [ ] Focus lands in the search field on open, without clicking.
- [ ] ↑/↓ move the selection; ↩ activates; esc closes.
- [ ] **esc inside the add-peer form goes BACK to the list, not all the way
      out.**
- [ ] ⇥ moves between the three form fields.
- [ ] The token field masks its input.
- [ ] **Tab and pane chords (⌘T, ⌘W, ⌘1-9) do NOT fire underneath the
      picker** while it is open.
- [ ] ⌘N reaches "Add peer…".

## 3. The "New tab" race (the one branch built to refuse guessing)

`create-tab` doesn't report which tab it made, so the picker diffs the next
`sessions` push and refuses to guess when two appear at once.

- [ ] Choose "New tab". A tab appears on the peer and is mirrored here.
- [ ] **Type a filter first** (e.g. `log`), then arrow up to "New tab" and
      hit ↩. The filter must clear so the result is visible — this was a
      real bug found in review; it applies to both the ambiguity prompt and
      the timeout message.
- [ ] Force the ambiguous case if you can: choose "New tab" here while
      creating one at the peer's own desk at the same moment. You should get
      "2 tabs appeared … pick the one you meant" with **both new rows
      visible and marked**.
- [ ] Force the timeout: choose "New tab" against a peer that won't answer.
      After 10s you should get an explanatory message, not a hang. Judge
      whether 10s feels right.

## 4. The mirror itself

- [ ] The tab bar shows `<peer> · <tab title>`, and it reads well at real
      widths.
- [ ] Type in a mirrored pane; it reaches the peer's shell.
- [ ] Scrollback, text selection, copy-on-select, your theme and font, the
      context menu and link highlighting all work — it is a real ghostty
      surface, so they should.
- [ ] Split the peer's tab **at the peer's desk**; the split appears here
      with the same ratio.
- [ ] ⌘D here; the split appears on the peer *and* here, and does **not**
      flicker in first (nothing is applied optimistically).
- [ ] Rename and recolour a pane here; both propagate to the peer.
- [ ] Drag a divider here; it moves on the peer **on mouse-up**, not during
      the drag.
- [ ] cmd+ctrl+arrow and cmd+ctrl+= also move the peer's dividers. Note
      these step at **round-trip rate, not key-repeat rate** — that is
      inherent to the no-optimistic-edit rule, not a bug, but see whether it
      feels acceptable in practice.
- [ ] ⌘⇧S on a mirrored tab is refused. **It currently reports only via
      NSLog** — there is no non-modal error surface in the app — so this
      will look like nothing happening. Decide whether that's acceptable.

## 5. Connection state (the status strip has never been drawn)

- [ ] Put the peer to sleep, or drop wifi. The pane shows a dim
      `reconnecting to <peer>…` line **over preserved scrollback** — the
      pane must not clear.
- [ ] Wake it. The pane re-attaches and the peer replays its ring buffer, so
      you land where you left off.
- [ ] Rotate the peer's token (delete `~/.config/quik-term/remote-token` on
      it and restart). Your mirror should go to a **refused** state with a
      reason and **stop retrying** — it must not spin, because the peer
      allows only 3 auth failures per 300s and blind retry would lock you
      out of your own Mac for five minutes at a time.

## 6. Restore

- [ ] Quit and relaunch with a mirrored tab open. It comes back and
      reconnects.
- [ ] Relaunch the **peer** first (so its tab ids change), then relaunch
      here. The mirrored tab should show a visible
      **"that tab is no longer on <peer>"** state — it must NOT silently
      attach you to a different shell that happens to share a title.

## 7. The sizing trade-off (affects the person at the other desk)

- [ ] With the peer's panel **visible** and its default `resize_policy =
      "hidden_only"`, attach a mirror from here. The peer's panes **will
      reflow** — a mirror claims grid priority deliberately. Confirm it
      behaves as documented and decide whether you want that default.
- [ ] Set the peer to `resize_policy = "local_wins"` and reload its config.
      Now attaching must **not** reflow it; your pane letterboxes instead.
      This is how someone at the peer's desk refuses.

## 8. Both security boundaries, end to end

These are test-covered, but worth one live confirmation since they are the
feature's real risk.

- [ ] Attach a browser client to **this** Mac (phone or another browser).
      The mirrored tab must be **absent** from its tab list, and its panes
      unaddressable.
- [ ] With a mirrored tab focused here, use that browser client's file
      browser. It must show **your** home directory, never the peer's path.
- [ ] From that browser client, create a tab. It must open at a local path,
      never the peer's working directory.

## 9. Files, both directions

Install this build on **both** Macs first. Every verb is gated on what the
peer advertises in `hello`, so an older peer refuses with a sentence rather
than doing something surprising — correct, but it looks like a bug if you
only upgraded one side. The most likely one to meet: ⌘D on a mirrored pane
saying "cannot split a pane — update it on that Mac".

- [ ] With a mirrored pane focused, ⌘⇧F lists the **peer's** filesystem at
      the peer's cwd. `cd` moves the peer's pane, not a local one.
- [ ] Click a file. It fetches with visible progress and opens in your
      mapped app. Cancel a large one mid-fetch — no partial file should be
      presented as complete.
- [ ] Edit it and save. The change lands on the peer's original path.
- [ ] Force a conflict: fetch a file, change it **on the peer**, then save
      your local copy. Neither copy may be clobbered; both should be named.
- [ ] Kill the peer mid-write. The original must be intact — the write
      stages elsewhere and renames into place — and your bytes must be
      recoverable from `~/Library/Application Support/QuikTerm/
      unsaved-peer-edits/`.
- [ ] Paste a screenshot into a mirrored pane. It transfers to the peer and
      types the **peer's** path, so Claude Code there can read it.
- [ ] Drop several files at once, and a mix of files and images.
- [ ] Make a transfer fail (disconnect mid-way). **Nothing** may be typed
      into the peer's shell — a plausible-looking path for a file that never
      arrived is the exact failure this is built to prevent.

## Known gaps, so they don't surprise you

- ⌘⇧S refusal is NSLog-only (no error surface exists to use).
- 16 mirrored panes per peer is a hard cap (one WebSocket, stream ids 0-15).
  The 17th fails loudly rather than rendering blank.
- A `PeerClient` retry timer cannot be cancelled, so up to 30s of idle timer
  survives `stop()`. Verified it cannot resurrect a stopped client; left
  deliberately, reasoning recorded at the call site.
- Nothing prunes the peer's dropped-file directory *during* a run — it is
  pruned by age at launch, on both sides.

## Follow-ups still open

Most of the original list was closed by the hardening pass. What remains:

1. **A detached pane stays on screen with no indication, and ⌘W on it still
   sends `close-tab`.** So a user looking at a frozen mirrored pane presses
   ⌘W and unknowingly ends the peer's live shell. Not a regression — ⌘W on
   a mirror has always meant "close it there" — but the missing visual cue
   is what makes it a trap. The highest-value thing left.
2. **Externally-killed relay race.** A SIGKILLed relay's socket EOF and
   ghostty's child-exit both hop to main unordered, so the relay-death fix
   narrows the window without closing it. The cap and write-error paths
   *are* strictly ordered, so this only affects an external kill. An atomic
   `relayDied` flag set inside `detachRelay` would close it in a few lines.
3. **`create-tab` has no reply.** The picker identifies a newly created tab
   by diffing the next `sessions` push, and refuses to guess when two appear
   at once. Giving `create-tab` a reply or an echoed request id would remove
   the ambiguity entirely. Keep the diff rule as the fallback.
4. **`fs-open` fetches rather than opening in place.** A remote file opens a
   local copy; there is no "open on the peer's screen" and no streaming
   edit. Fine for now, and worth knowing it is a copy.

### Closed by the hardening pass

App-quit teardown (detaches now flush before clients stop, and both
`qtpeer-*` and `qtmux-*` sockets are unlinked); the `relayFD`/`DispatchSourceWrite`
close race (hold-counted descriptor, order-independent, in both
`RemotePaneSession` and `PtySession`); socket-name collisions
(`<prefix>-<pid>-<seq>-<rand>`); the ungated `split` verb; the
close-before-prune ordering (now pinned by a test that fails if the lines
are swapped); and pruning of both peer-side transfer directories.
