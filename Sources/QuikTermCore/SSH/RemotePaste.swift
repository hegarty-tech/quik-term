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
    static func finalText(
        items: [ClipboardPaste.Item],
        localText: String,
        foregroundPid: pid_t?,
        detect: (pid_t) -> SSHDestination? = { SSHDestination.detect(startingAt: $0) },
        transfer: @escaping ([String], SSHDestination,
                             @escaping (Result<[String], RemoteTransfer.Failure>) -> Void) -> Void
            = { RemoteTransfer.upload(localPaths: $0, to: $1, completion: $2) },
        notify: @escaping (_ title: String, _ body: String) -> Void,
        completion: @escaping (String) -> Void
    ) {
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
