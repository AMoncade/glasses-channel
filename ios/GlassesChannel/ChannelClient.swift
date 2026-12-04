import Foundation

// Wire format: server/src/protocol.ts is the source of truth.

struct OutgoingAsk: Encodable {
    let type = "ask"
    let id: String
    let text: String
    let image: String?
    let device: String
}

struct OutgoingPermission: Encodable {
    let type = "permission"
    let request_id: String
    let behavior: String
}

struct OutgoingPing: Encodable {
    let type = "ping"
}

struct ServerMessage: Decodable, Equatable {
    let type: String
    var text: String?
    var reply_to: String?
    var id: String?
    var request_id: String?
    var tool_name: String?
    var description: String?
    var input_preview: String?
    var behavior: String?
    var message: String?
    var version: String?
}

enum ChannelError: LocalizedError {
    case notConnected
    var errorDescription: String? { "Pas connecté à l'ordinateur" }
}

/// One WebSocket to the PC, through Tailscale. Reconnects on its own while wanted.
@MainActor
final class ChannelClient: ObservableObject {
    enum Status: Equatable {
        case off, connecting, connected, failed(String)
        var label: String {
            switch self {
            case .off: return "Déconnecté"
            case .connecting: return "Connexion…"
            case .connected: return "Connecté"
            case .failed(let why): return why
            }
        }
    }

    @Published private(set) var status: Status = .off
    var onMessage: ((ServerMessage) -> Void)?

    private let session = URLSession(configuration: .default)
    private var task: URLSessionWebSocketTask?
    private var url: URL?
    private var token = ""
    private var wanted = false
    private var generation = 0
    private var retryDelay: TimeInterval = 1
    private var retryWork: DispatchWorkItem?
    private var pingTimer: Timer?

    func connect(url: URL, token: String) {
        self.url = url
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        wanted = true
        retryDelay = 1
        open()
    }

    func disconnect() {
        wanted = false
        teardown()
        status = .off
    }

    /// Reconnect now if we should be connected and are not (e.g. app came back to the foreground).
    func nudge() {
        guard wanted else { return }
        switch status {
        case .connected, .connecting: return
        default: open()
        }
    }

    func send<T: Encodable>(_ value: T) async throws {
        guard let task, status == .connected else { throw ChannelError.notConnected }
        let data = try JSONEncoder().encode(value)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private func open() {
        teardown()
        guard let url else { return }
        generation += 1
        let gen = generation
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 20
        let t = session.webSocketTask(with: request)
        t.maximumMessageSize = 8 * 1024 * 1024
        task = t
        status = .connecting
        t.resume()
        receive(t, gen)
        pingTimer = Timer.scheduledTimer(withTimeInterval: 25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.status == .connected else { return }
                try? await self.send(OutgoingPing())
            }
        }
    }

    private func receive(_ t: URLSessionWebSocketTask, _ gen: Int) {
        t.receive { [weak self] result in
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                switch result {
                case .success(let message):
                    if case .string(let text) = message,
                       let m = try? JSONDecoder().decode(ServerMessage.self, from: Data(text.utf8)) {
                        if m.type == "hello" {
                            self.status = .connected
                            self.retryDelay = 1
                        }
                        self.onMessage?(m)
                    }
                    self.receive(t, gen)
                case .failure(let error):
                    self.failed(error, t, gen)
                }
            }
        }
    }

    private func failed(_ error: Error, _ t: URLSessionWebSocketTask, _ gen: Int) {
        guard gen == generation else { return }
        var reason = error.localizedDescription
        var retry = wanted
        if let http = t.response as? HTTPURLResponse {
            switch http.statusCode {
            case 401:
                reason = "Jeton refusé par l'ordinateur"
                retry = false
            case 403:
                reason = "Compte Tailscale refusé par l'ordinateur"
                retry = false
            case 502, 503, 504:
                reason = "L'ordinateur répond, mais Claude Code n'a pas le channel ouvert"
            default:
                break
            }
        }
        teardown()
        status = .failed(reason)
        guard retry else { return }
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.open() }
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: work)
        retryDelay = min(retryDelay * 2, 15)
    }

    private func teardown() {
        retryWork?.cancel()
        retryWork = nil
        pingTimer?.invalidate()
        pingTimer = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        generation += 1
    }
}
