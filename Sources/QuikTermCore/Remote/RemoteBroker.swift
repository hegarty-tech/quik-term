import Foundation
import QuikTermControl

/// Bridges WebSocket connections to the facade and pty sessions. Owns
/// no networking: the server (Task 14) feeds it decoded frames and gives
/// it send callbacks, which keeps every rule here unit-testable.
final class RemoteBroker {
    private let facade: AppFacade
    private let auth: RemoteAuth
    private let main: (@escaping () -> Void) -> Void
    private var connections: [ObjectIdentifier: Connection] = [:]

    init(facade: AppFacade, auth: RemoteAuth,
         main: @escaping (@escaping () -> Void) -> Void
            = { DispatchQueue.main.async(execute: $0) }) {
        self.facade = facade
        self.auth = auth
        self.main = main
    }

    func open(host: String,
              sendText: @escaping (String) -> Void,
              sendBinary: @escaping (Data) -> Void) -> Connection {
        let connection = Connection(broker: self, host: host,
                                    sendText: sendText, sendBinary: sendBinary)
        connections[ObjectIdentifier(connection)] = connection
        connection.send(.hello(version: 1))
        return connection
    }

    /// Push the current tab tree to every authed connection. Main thread.
    func broadcastSessions() {
        let tabs = facade.listTabs()
        for connection in connections.values where connection.authed {
            connection.send(.sessions(tabs))
        }
    }

    fileprivate func forget(_ connection: Connection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
    }

    final class Connection {
        private unowned let broker: RemoteBroker
        private let host: String
        private let sendText: (String) -> Void
        private let sendBinary: (Data) -> Void
        private(set) var authed = false
        private var attached: PtySession?
        private let sinkID = UUID()

        fileprivate init(broker: RemoteBroker, host: String,
                         sendText: @escaping (String) -> Void,
                         sendBinary: @escaping (Data) -> Void) {
            self.broker = broker
            self.host = host
            self.sendText = sendText
            self.sendBinary = sendBinary
        }

        fileprivate func send(_ message: RemoteServerMessage) {
            sendText(message.encoded())
        }

        func handleText(_ text: String) {
            guard let message = RemoteClientMessage.decode(text) else {
                send(.error(code: "bad_request", message: "unrecognized message"))
                return
            }
            if case .auth(let token) = message {
                if broker.auth.verify(token, from: host) {
                    authed = true
                    send(.authed)
                    broker.main { [weak self] in
                        guard let self else { return }
                        self.send(.sessions(self.broker.facade.listTabs()))
                    }
                } else {
                    send(.error(code: "auth", message: "invalid token"))
                }
                return
            }
            guard authed else {
                send(.error(code: "unauthorized", message: "auth first"))
                return
            }
            broker.main { [weak self] in self?.handleAuthed(message) }
        }

        /// Main thread: facade calls touch AppKit state.
        private func handleAuthed(_ message: RemoteClientMessage) {
            let facade = broker.facade
            switch message {
            case .auth:
                break // handled above
            case .list:
                send(.sessions(facade.listTabs()))
            case .attach(let target, let cols, let rows):
                detach()
                switch facade.muxSession(target: target) {
                case .failure(let failure):
                    send(.error(code: failure.code.rawValue, message: failure.message))
                case .success(let session):
                    attached = session
                    // Replay first, THEN resize: the SIGWINCH-triggered
                    // redraw cleans up replay artifacts (spec).
                    let replay = session.addSink(id: sinkID) { [weak self] data in
                        self?.sendBinary(data)
                    }
                    session.onExit = { [weak self] in
                        self?.send(.exited)
                        self?.attached = nil
                    }
                    if !replay.isEmpty { sendBinary(replay) }
                    session.setRemoteGrid(cols: cols, rows: rows)
                    send(.attached(target: target ?? "focused"))
                }
            case .detach:
                detach()
            case .resize(let cols, let rows):
                attached?.setRemoteGrid(cols: cols, rows: rows)
            case .createTab(let cwd):
                _ = facade.newTab(cwd: cwd, title: nil)
                broker.broadcastSessions()
            case .closeTab(let target):
                if let failure = facade.close(target: target) {
                    send(.error(code: failure.code.rawValue, message: failure.message))
                } else {
                    broker.broadcastSessions()
                }
            }
        }

        func handleBinary(_ data: Data) {
            attached?.write(data)
        }

        private func detach() {
            guard let session = attached else { return }
            session.removeSink(id: sinkID)
            session.clearRemoteGrid()
            session.onExit = nil
            attached = nil
        }

        func closed() {
            detach()
            broker.forget(self)
        }
    }
}
