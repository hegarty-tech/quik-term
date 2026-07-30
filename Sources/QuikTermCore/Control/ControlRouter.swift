import Foundation
import QuikTermControl

/// Wire line in, response out. Owns request validation and the
/// run-with-wait polling loop; everything stateful goes through AppFacade.
final class ControlRouter {
    static let waitPollInterval = 0.5
    static let defaultWaitTimeout = 30.0

    private let facade: AppFacade
    private let scheduler: ControlScheduling

    init(facade: AppFacade, scheduler: ControlScheduling) {
        self.facade = facade
        self.scheduler = scheduler
    }

    func handle(line: String, completion: @escaping (ControlResponse) -> Void) {
        guard let request = ControlCodec.decodeRequest(line) else {
            return completion(.failure(.badRequest, "malformed request"))
        }
        guard request.v == 1 else {
            return completion(.failure(.badRequest, "unsupported protocol version \(request.v)"))
        }
        var args = request.args ?? ControlArgs()
        if let errorResponse = resolveNames(in: &args) {
            return completion(errorResponse)
        }

        switch request.cmd {
        case "ping":
            completion(ControlResponse(ok: true, data: ControlData(version: facade.appVersion())))

        case "list":
            completion(ControlResponse(ok: true, data: ControlData(tabs: facade.listTabs())))

        case "new-tab":
            let (tab, pane) = facade.newTab(cwd: args.cwd, title: args.title)
            completion(ControlResponse(ok: true, data: ControlData(tab: tab, pane: pane)))

        case "split":
            let sideBySide: Bool
            switch args.direction {
            case "right": sideBySide = true
            case "down": sideBySide = false
            default:
                return completion(.failure(.badRequest, "split direction must be right or down"))
            }
            complete(facade.split(pane: args.pane, sideBySide: sideBySide, name: args.name)
                .map { ControlData(pane: $0) }, completion)

        case "focus":
            guard let target = args.target else {
                return completion(.failure(.badRequest, "focus needs a target"))
            }
            complete(facade.focus(target: target), completion)

        case "close":
            guard let target = args.target else {
                return completion(.failure(.badRequest, "close needs a target"))
            }
            complete(facade.close(target: target), completion)

        case "name":
            guard let text = args.text else {
                return completion(.failure(.badRequest, "name needs text"))
            }
            complete(facade.namePane(args.pane, name: text), completion)

        case "title":
            guard let tab = args.tab, let text = args.text else {
                return completion(.failure(.badRequest, "title needs a tab and text"))
            }
            complete(facade.titleTab(tab, title: text), completion)

        case "run":
            guard let command = args.text else {
                return completion(.failure(.badRequest, "run needs a command"))
            }
            handleRun(command: command, args: args, completion: completion)

        case "read":
            complete(facade.readText(pane: args.pane, history: args.history)
                .map { ControlData(text: $0) }, completion)

        case "panel":
            // The action rides in `text`, not `target`: `target` goes
            // through resolveNames, which would hunt for a pane or tab
            // called "show" and fail before dispatch.
            guard let action = args.text else {
                return completion(.failure(.badRequest, "panel needs show, hide, toggle or status"))
            }
            let wanted: Bool?
            switch action {
            case "show": wanted = true
            case "hide": wanted = false
            case "toggle": wanted = !facade.panelVisible()
            case "status": wanted = nil
            default:
                return completion(.failure(
                    .badRequest, "panel action must be show, hide, toggle or status"))
            }
            if let wanted { facade.setPanelVisible(wanted) }
            completion(ControlResponse(ok: true,
                                       data: ControlData(visible: facade.panelVisible())))

        case "browser":
            // The URL rides in `text`, like `panel`'s action: `target` goes
            // through resolveNames, which would hunt for a pane called
            // "https://…" and fail before dispatch.
            guard let url = args.text else {
                return completion(.failure(.badRequest, "browser needs a url"))
            }
            complete(facade.openBrowser(url: url), completion)

        case "browser-url":
            // `quikterm browser --url [target]`. Distinct wire command, and
            // `target` on purpose: it *should* be name-resolved, like every
            // other targeted verb. nil target = the active tab.
            complete(facade.browserURL(target: args.target)
                .map { ControlData(url: $0) }, completion)

        default:
            completion(.failure(.badRequest, "unknown command: \(request.cmd)"))
        }
    }

    private func handleRun(
        command: String, args: ControlArgs,
        completion: @escaping (ControlResponse) -> Void
    ) {
        switch facade.paneBusy(args.pane) {
        case .failure(let failure):
            return completion(.failure(failure.code, failure.message))
        case .success(true):
            return completion(.failure(.paneBusy, "pane's foreground process is not an idle shell"))
        case .success(false):
            break
        }
        if let failure = facade.run(pane: args.pane, command: command) {
            return completion(.failure(failure.code, failure.message))
        }
        guard args.wait == true else {
            return completion(ControlResponse(ok: true))
        }
        let deadline = args.timeout ?? Self.defaultWaitTimeout
        pollUntilIdle(pane: args.pane, remaining: deadline, completion: completion)
    }

    /// Resolves name-form targets to %/@ ids against the live tab
    /// snapshot before dispatch. Each field has a fixed namespace:
    /// pane → panes, tab → tabs, target → either (pane wins).
    private func resolveNames(in args: inout ControlArgs) -> ControlResponse? {
        func fix(_ field: inout String?, _ kind: TargetKind) -> ControlResponse? {
            guard let raw = field else { return nil }
            switch ControlNameResolver.resolve(target: raw, kind: kind,
                                               tabs: facade.listTabs()) {
            case .success(let target):
                if kind == .pane, case .tab = target {
                    return .failure(.badRequest, "\(raw) is a tab id, but this command targets a pane")
                }
                if kind == .tab, case .pane = target {
                    return .failure(.badRequest, "\(raw) is a pane id, but this command targets a tab")
                }
                field = target.id
                return nil
            case .failure(let failure):
                return Self.response(for: failure)
            }
        }
        return fix(&args.pane, .pane) ?? fix(&args.tab, .tab) ?? fix(&args.target, .either)
    }

    private static func response(for failure: ResolveFailure) -> ControlResponse {
        switch failure {
        case .badRequest(let message):
            return .failure(.badRequest, message)
        case .notFound(let message):
            return .failure(.notFound, message)
        case .ambiguous(let message, let candidates):
            var response = ControlResponse.failure(.ambiguous, message)
            response.data = ControlData(candidates: candidates)
            return response
        }
    }

    /// Waits for the shell prompt to come back: the command's process is
    /// the pane's foreground process while it runs, so busy==false means
    /// done. The first poll is one interval in — a command needs a moment
    /// to even start, and an instant busy-check would race it.
    private func pollUntilIdle(
        pane: String?, remaining: Double,
        completion: @escaping (ControlResponse) -> Void
    ) {
        // Strong capture on purpose: the poll chain must outlive external
        // references to the router so completion fires exactly once. It
        // self-terminates within the wait deadline, so nothing leaks.
        scheduler.after(Self.waitPollInterval) { [self] in
            switch self.facade.paneBusy(pane) {
            case .failure(let failure): // pane died mid-wait
                completion(.failure(failure.code, failure.message))
            case .success(false):
                self.complete(self.facade.readText(pane: pane, history: nil)
                    .map { ControlData(text: $0) }, completion)
            case .success(true):
                let left = remaining - Self.waitPollInterval
                if left <= 0 {
                    let screen = (try? self.facade.readText(pane: pane, history: nil).get()) ?? ""
                    var resp = ControlResponse.failure(.waitTimeout, "command still running")
                    resp.data = ControlData(text: screen)
                    completion(resp)
                } else {
                    self.pollUntilIdle(pane: pane, remaining: left, completion: completion)
                }
            }
        }
    }

    private func complete(
        _ result: Result<ControlData, ControlFailure>,
        _ completion: (ControlResponse) -> Void
    ) {
        switch result {
        case .success(let data): completion(ControlResponse(ok: true, data: data))
        case .failure(let failure): completion(.failure(failure.code, failure.message))
        }
    }

    private func complete(
        _ failure: ControlFailure?, _ completion: (ControlResponse) -> Void
    ) {
        if let failure { completion(.failure(failure.code, failure.message)) }
        else { completion(ControlResponse(ok: true)) }
    }
}
