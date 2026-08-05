import Foundation

/// Decides what a paste/drop should type when the pane may be an ssh
/// session: transfers file/image paths to the remote host and completes
/// with remote paths, or falls back to the local text on any failure.
/// Every dependency is injected so the decision logic tests without
/// processes, pasteboards, or a live surface.
enum RemotePaste {
    /// How a mirrored pane's files get to the machine its shell is on:
    /// `RemoteTabHost.sendFilesToPeer`, injected so this decision logic tests
    /// without a peer, a socket or a surface. Answers the **peer's** paths, in
    /// the order it was given the local ones.
    typealias PeerSend = (_ localPaths: [String],
                          _ done: @escaping (PeerDropResult) -> Void) -> Void

    /// What to say when a paste carrying files or images lands in a mirrored
    /// pane that has no way to send them — nil when there is nothing to refuse.
    ///
    /// The paths in `items` name files on **this** Mac; the shell they would be
    /// typed into is on the **peer**. So typing them produces a command naming a
    /// path that either does not exist over there or — far worse — exists and is
    /// a different file. The ssh transfer path below cannot save it either: it
    /// keys off `foregroundPid`, which is nil by design for a mirrored pane
    /// (`GhosttySurfaceView.foregroundSource`), so it never even runs and the
    /// local path would be typed verbatim.
    ///
    /// Since piece 3 the ordinary answer is to **send the bytes** (`fs-put`, see
    /// `finalText`), so this is now only reached when there is no transport at
    /// all — a surface with no delegate, or a pane whose tab is not a mirror
    /// after all. It stays because "nothing was typed and nothing was said" is
    /// the second worst outcome after typing the wrong path.
    ///
    /// Text-only pastes are untouched: text means the same thing on both
    /// machines, and pasting a command into a mirrored shell is the ordinary
    /// thing to do.
    static func mirroredPaneRefusal(items: [ClipboardPaste.Item],
                                    isMirroredPane: Bool) -> String? {
        guard isMirroredPane else { return nil }
        let paths = ClipboardPaste.localPaths(items)
        guard !paths.isEmpty else { return nil }
        let what = paths.count == 1
            ? (paths[0] as NSString).lastPathComponent
            : "\(paths.count) files"
        return "\(what) is on this Mac, and this pane's shell is on another one. "
            + "QuikTerm could not reach that Mac to copy it across, and typing "
            + "the local path would name the wrong file."
    }

    /// What to type once the peer has taken the files, or nil if what came back
    /// cannot be trusted to name them.
    ///
    /// **The whole promise of this piece is in the count check.** `substituting`
    /// swaps paths positionally and leaves any it has no replacement for exactly
    /// as they were — which for a mirror would mean typing a local path, the
    /// precise bug this exists to remove. So a batch that came back short is not
    /// partially substituted: it is refused.
    static func peerText(items: [ClipboardPaste.Item], peerPaths: [String]) -> String? {
        guard peerPaths.count == ClipboardPaste.localPaths(items).count else { return nil }
        return ClipboardPaste.joined(
            ClipboardPaste.substituting(items, remotePaths: peerPaths))
    }

    /// Completes exactly once, synchronously when no transfer is needed.
    /// A transfer running longer than 2 seconds posts a progress notice
    /// via `notify` (spec: nothing is typed until the transfer lands).
    ///
    /// Two routes, one ending. An **ssh** pane's files go over `scp`; a
    /// **mirrored** pane's go over the peer's own authenticated channel
    /// (`sendToPeer`). Both come back with the far end's paths and both then run
    /// the same `ClipboardPaste.substituting` — there is deliberately no second
    /// copy of "what gets typed".
    ///
    /// The one difference is what a failure means. The ssh route falls back to
    /// the local text, which is harmless: the pane's shell is on this Mac, so
    /// the local path is a real path there. The mirror route **must not** —
    /// its shell is somewhere else — so every failure types nothing at all and
    /// says why.
    static func finalText(
        items: [ClipboardPaste.Item],
        localText: String,
        foregroundPid: pid_t?,
        isMirroredPane: Bool = false,
        detect: (pid_t) -> SSHDestination? = { SSHDestination.detect(startingAt: $0) },
        transfer: @escaping ([String], SSHDestination,
                             @escaping (Result<[String], RemoteTransfer.Failure>) -> Void) -> Void
            = { RemoteTransfer.upload(localPaths: $0, to: $1, completion: $2) },
        sendToPeer: PeerSend? = nil,
        peerName: String = "the other Mac",
        notify: @escaping (_ title: String, _ body: String) -> Void,
        completion: @escaping (String) -> Void
    ) {
        if isMirroredPane {
            sendToMirroredPeer(items: items, localText: localText,
                               sendToPeer: sendToPeer, peerName: peerName,
                               notify: notify, completion: completion)
            return
        }
        let paths = ClipboardPaste.localPaths(items)
        guard !paths.isEmpty, let pid = foregroundPid,
              let dest = detect(pid) else {
            completion(localText)
            return
        }

        let progress = DispatchWorkItem {
            notify("QuikTerm", "Copying to \(dest.destination)…")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: progress)

        transfer(paths, dest) { result in
            progress.cancel()
            switch result {
            case .success(let remote):
                completion(ClipboardPaste.joined(
                    ClipboardPaste.substituting(items, remotePaths: remote))
                    ?? localText)
            case .failure(let error):
                notify("Couldn't copy to \(dest.destination)",
                       "\(error.message) — pasted the local path instead")
                completion(localText)
            }
        }
    }

    /// The mirrored-pane route: send the bytes to the peer, then type the
    /// **peer's** paths.
    ///
    /// Every ending that is not "all of them landed and the peer said where"
    /// types nothing. There is no fallback to the local text and there must
    /// never be one: this pane's shell is on another machine, and a local path
    /// typed there is either meaningless or names somebody else's file.
    private static func sendToMirroredPeer(
        items: [ClipboardPaste.Item],
        localText: String,
        sendToPeer: PeerSend?,
        peerName: String,
        notify: @escaping (_ title: String, _ body: String) -> Void,
        completion: @escaping (String) -> Void
    ) {
        let paths = ClipboardPaste.localPaths(items)
        // Text means the same thing on both machines. Unchanged, and it is the
        // overwhelmingly common paste.
        guard !paths.isEmpty else {
            completion(localText)
            return
        }
        guard let sendToPeer else {
            // No transport at all. Nothing is typed, and the reason is said out
            // loud — see `mirroredPaneRefusal`.
            notify("Can't paste that into a mirrored pane",
                   mirroredPaneRefusal(items: items, isMirroredPane: true) ?? "")
            completion("")
            return
        }
        let what = paths.count == 1
            ? (paths[0] as NSString).lastPathComponent
            : "\(paths.count) files"
        // Only if it is slow: a screenshot lands in well under this, and a
        // notification for every paste would be noise.
        let progress = DispatchWorkItem { notify("QuikTerm", "Copying \(what) to \(peerName)…") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: progress)

        sendToPeer(paths) { result in
            progress.cancel()
            switch result {
            case .paths(let peerPaths):
                guard let text = peerText(items: items, peerPaths: peerPaths) else {
                    // The count did not line up, so some path would have been
                    // typed as its local self. Refused whole.
                    notify("Couldn't copy \(what) to \(peerName)",
                           "\(peerName) did not say where every file went — nothing was typed")
                    completion("")
                    return
                }
                completion(text)
            case .failed(let reason):
                notify("Couldn't copy \(what) to \(peerName)",
                       "\(reason) — nothing was typed, because the local path "
                           + "would name the wrong file on \(peerName)")
                completion("")
            }
        }
    }
}
