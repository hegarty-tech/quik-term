import Foundation

/// Decides what a paste/drop should type when the pane may be an ssh
/// session: transfers file/image paths to the remote host and completes
/// with remote paths, or falls back to the local text on any failure.
/// Every dependency is injected so the decision logic tests without
/// processes, pasteboards, or a live surface.
enum RemotePaste {
    /// Completes exactly once, synchronously when no transfer is needed.
    /// A transfer running longer than 2 seconds posts a progress notice
    /// via `notify` (spec: nothing is typed until the transfer lands).
    /// **INTERIM — piece 3 (paste/drop into a mirrored pane) replaces this
    /// with a real transfer.** Whether a paste carrying file or image paths
    /// must be refused because the pane is a mirror.
    ///
    /// The paths in `items` name files on **this** Mac; the shell they would
    /// be typed into is on the **peer**. So typing them produces a command
    /// naming a path that either does not exist over there or — far worse —
    /// exists and is a different file. The ssh transfer path below cannot save
    /// it either: it keys off `foregroundPid`, which is nil by design for a
    /// mirrored pane (`GhosttySurfaceView.foregroundSource`), so it never even
    /// runs and the local path is typed verbatim. That is silent and
    /// damaging, and refusing out loud is strictly better until the bytes can
    /// actually be sent (piece 3, via `fs-write`).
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
            + "QuikTerm cannot copy it across yet, and typing the local path "
            + "would name the wrong file."
    }

    static func finalText(
        items: [ClipboardPaste.Item],
        localText: String,
        foregroundPid: pid_t?,
        isMirroredPane: Bool = false,
        detect: (pid_t) -> SSHDestination? = { SSHDestination.detect(startingAt: $0) },
        transfer: @escaping ([String], SSHDestination,
                             @escaping (Result<[String], RemoteTransfer.Failure>) -> Void) -> Void
            = { RemoteTransfer.upload(localPaths: $0, to: $1, completion: $2) },
        notify: @escaping (_ title: String, _ body: String) -> Void,
        completion: @escaping (String) -> Void
    ) {
        // Before anything else: see `mirroredPaneRefusal`. Completes with the
        // empty string — nothing is typed — and says why out loud, because a
        // paste that does nothing at all with no explanation is the second
        // worst outcome after typing the wrong path.
        if let refusal = mirroredPaneRefusal(items: items, isMirroredPane: isMirroredPane) {
            notify("Can't paste that into a mirrored pane", refusal)
            completion("")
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
}
