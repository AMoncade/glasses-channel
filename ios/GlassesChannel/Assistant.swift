import Combine
import MWDATCore
import SwiftUI
import UIKit

/// Ties it together: listen → photo → send to the PC → speak the reply. Also answers
/// Claude Code's permission prompts by voice ("oui" / "non") or with buttons.
@MainActor
final class Assistant: ObservableObject {
    enum Phase: Equatable {
        case idle, listening, sending, waiting, speaking
    }

    struct Line: Identifiable, Equatable {
        let id = UUID()
        let fromClaude: Bool
        let text: String
    }

    @Published private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { audioFollowsPhase() } }
    }
    @Published private(set) var partial = ""
    @Published private(set) var lines: [Line] = []
    @Published private(set) var pendingPermission: ServerMessage?
    @Published private(set) var lastPhoto: UIImage?
    @Published var banner: String?

    let settings: Settings
    let channel: ChannelClient
    let glasses: Glasses
    private let phoneCamera: PhoneCamera
    private let listener: SpeechListener
    private let speaker: Speaker
    private var toSpeak: [String] = []
    private var permissionTries = 0
    private var audioRelease: Task<Void, Never>?
    private var speechTurn = 0
    /// Questions asked through Siri, waiting for their reply (Siri says it, not the app).
    private var siriWaiters: [String: CheckedContinuation<String?, Never>] = [:]
    private var photoWaiter: CheckedContinuation<Data?, Never>?

    /// One instance for the app window and the Siri intent.
    static let shared: Assistant = {
        var configureError: String?
        do {
            try Wearables.configure()
        } catch {
            configureError = error.localizedDescription
        }
        return Assistant(configureError: configureError)
    }()
    private var bag: Set<AnyCancellable> = []

    init(configureError: String?) {
        settings = Settings()
        channel = ChannelClient()
        glasses = Glasses(available: configureError == nil)
        phoneCamera = PhoneCamera()
        listener = SpeechListener()
        speaker = Speaker()
        if let configureError { banner = "Le kit Meta n'a pas démarré : \(configureError)" }

        // Views observe this object only; forward changes from the parts.
        for publisher in [settings.objectWillChange.eraseToAnyPublisher(),
                          channel.objectWillChange.eraseToAnyPublisher(),
                          glasses.objectWillChange.eraseToAnyPublisher()] {
            publisher.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        }
        glasses.$lastError.compactMap { $0 }.sink { [weak self] message in self?.banner = message }.store(in: &bag)
        // Start the glasses camera as soon as Meta AI has linked them and allowed the camera.
        glasses.$registration.combineLatest(glasses.$cameraGranted)
            .sink { [weak self] registration, granted in
                guard let self, registration == .registered, granted, self.settings.source == .glasses else { return }
                self.glasses.startCamera()
            }
            .store(in: &bag)

        channel.onMessage = { [weak self] message in self?.handle(message) }
        listener.onPartial = { [weak self] text in self?.partial = text }
        connect()
        applySource()
    }

    // MARK: Connection

    func connect() {
        guard let url = settings.url, settings.isComplete else {
            channel.disconnect()
            return
        }
        channel.connect(url: url, token: settings.token)
    }

    func pair(with url: URL) {
        guard let result = Pairing.parse(url) else {
            banner = "Ce code QR de jumelage n'est pas valide. Relance `npm run pair` sur le PC."
            return
        }
        settings.serverURL = result.serverURL
        settings.token = result.token
        connect()
        banner = "Jumelé avec l'ordinateur."
    }

    func becameActive() {
        channel.nudge()
    }

    /// Start whichever camera the settings ask for, stop the other.
    func applySource() {
        switch settings.source {
        case .glasses:
            phoneCamera.stop()
            if glasses.registration == .registered { glasses.startCamera() }
        case .phone:
            glasses.stopCamera()
            Task {
                let started = await phoneCamera.start()
                if !started { banner = "Accès à la caméra du téléphone refusé." }
            }
        case .none:
            glasses.stopCamera()
            phoneCamera.stop()
        }
    }

    // MARK: Talking

    /// The big button: start listening, or send what was heard, or interrupt the voice.
    func talk() {
        switch phase {
        case .speaking:
            speaker.stop()
            toSpeak.removeAll()
            phase = .idle
            startListening()
        case .listening:
            listener.stop(deliver: true)
        default:
            startListening()
        }
    }

    private func startListening() {
        Task {
            guard await SpeechListener.requestPermissions() else {
                banner = ListenError.notAllowed.localizedDescription
                return
            }
            audioRelease?.cancel()
            await AudioSession.prepare(.listen)
            do {
                partial = ""
                try listener.start(locale: settings.language) { [weak self] text in self?.heard(text) }
                phase = .listening
            } catch {
                phase = .idle
                banner = error.localizedDescription
            }
        }
    }

    private func heard(_ text: String) {
        partial = ""
        phase = .idle
        if let request = pendingPermission {
            answerPermission(from: text, request)
        } else if !text.isEmpty {
            Task { await ask(text) }
        } else {
            speakQueued()
        }
    }

    private func ask(_ text: String) async {
        phase = .sending
        let id = "q\(Int(Date().timeIntervalSince1970 * 1000))"
        var photo: Data?
        var device = "glasses"
        if settings.sendPhoto {
            switch settings.source {
            case .glasses: photo = await glasses.photoForQuestion()
            case .phone:
                device = "phone"
                photo = await phoneCamera.capture()
            case .none: break
            }
        }
        lastPhoto = photo.flatMap { UIImage(data: $0) }
        lines.append(Line(fromClaude: false, text: photo == nil ? text : "\(text) 📷"))
        do {
            try await channel.send(OutgoingAsk(id: id, text: text, image: photo?.base64EncodedString(), device: device))
            phase = .waiting
        } catch {
            phase = .idle
            say("Je ne suis pas connecté à ton ordinateur.")
        }
    }

    private func handle(_ m: ServerMessage) {
        switch m.type {
        case "reply":
            guard let text = m.text else { return }
            lines.append(Line(fromClaude: true, text: text))
            if let to = m.reply_to, siriWaiters[to] != nil {
                finishSiri(to, text)
            } else {
                say(text)
            }
        case "permission_request":
            pendingPermission = m
            permissionTries = 0
            let what = m.description ?? m.tool_name ?? "une action"
            say("Claude demande la permission : \(what). Oui ou non ?", listenAfter: true)
        case "permission_done", "permission_closed":
            // Answered here, or at the computer: stop asking.
            guard pendingPermission?.request_id == m.request_id else { return }
            pendingPermission = nil
            toSpeak.removeAll { $0.hasPrefix("Claude demande la permission") || $0.hasPrefix("Je n'ai pas compris") }
            if phase == .listening {
                listener.stop(deliver: false)
                phase = .idle
            }
        case "error":
            banner = m.message
            if phase == .sending || phase == .waiting { phase = .idle }
        default:
            break
        }
        if lines.count > 60 { lines.removeFirst(lines.count - 60) }
    }

    // MARK: Permission prompts

    func answerPermission(allow: Bool) {
        guard let id = pendingPermission?.request_id else { return }
        pendingPermission = nil
        Task {
            do {
                try await channel.send(OutgoingPermission(request_id: id, behavior: allow ? "allow" : "deny"))
                say(allow ? "D'accord." : "Refusé.")
            } catch {
                say("Je n'ai pas pu répondre, réponds sur l'ordinateur.")
            }
        }
    }

    private func answerPermission(from text: String, _ request: ServerMessage) {
        switch Self.yesOrNo(text) {
        case .some(let allow):
            answerPermission(allow: allow)
        case .none:
            permissionTries += 1
            if permissionTries < 2 {
                say("Je n'ai pas compris. Oui ou non ?", listenAfter: true)
            } else {
                say("Je laisse la question ouverte. Réponds dans l'appli ou sur l'ordinateur.")
            }
        }
    }

    nonisolated static func yesOrNo(_ text: String) -> Bool? {
        let words = Set(text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'-")).inverted)
            .filter { !$0.isEmpty })
        // Dictation may write "d’accord" with a curly apostrophe: it then splits into "d" + "accord".
        let no: Set<String> = ["non", "no", "nope", "refuse", "refuser", "annule", "annuler", "stop"]
        let yes: Set<String> = ["oui", "ouais", "yes", "ok", "okay", "d'accord", "accord", "vas-y", "go", "accepte", "autorise", "certain"]
        if !words.isDisjoint(with: no) { return false }
        if !words.isDisjoint(with: yes) { return true }
        return nil
    }

    // MARK: Speaking

    private func say(_ text: String, listenAfter: Bool = false) {
        if listener.isListening {
            // Do not talk over the user; speak once they are done.
            toSpeak.append(text)
            return
        }
        phase = .speaking
        speechTurn += 1
        let turn = speechTurn
        Task {
            await AudioSession.prepare(.speak)
            // Interrupted (button pressed) or replaced while the audio was switching.
            guard turn == speechTurn, phase == .speaking else { return }
            speaker.say(text, language: settings.language, voiceID: settings.voiceID) { [weak self] in
                guard let self else { return }
                self.phase = .idle
                if !self.toSpeak.isEmpty {
                    self.speakQueued()
                } else if listenAfter || (self.settings.continuousListening && self.pendingPermission == nil) {
                    self.startListening()
                }
            }
        }
    }

    /// The "Écouter" button in Settings.
    func sampleVoice() {
        guard phase == .idle else { return }
        say(settings.language.hasPrefix("en")
            ? "Hi, this is Claude. This is how I sound in your glasses."
            : "Salut, c'est Claude. Voici ma voix dans tes lunettes.")
    }

    private func speakQueued() {
        guard !toSpeak.isEmpty else { return }
        let text = toSpeak.removeFirst()
        say(text, listenAfter: pendingPermission != nil && toSpeak.isEmpty)
    }

    // MARK: Siri

    /// A question asked through Siri ("Dis Siri, …", phone in the pocket): same path as the
    /// button, but the reply goes back to Siri, which says it, instead of the app's voice.
    func askFromSiri(_ question: String) async -> String {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "Je n'ai pas entendu de question." }
        guard settings.isComplete else { return "L'appli n'est pas encore jumelée avec ton ordinateur." }
        guard await connectedSoon() else {
            return "Je n'arrive pas à joindre ton ordinateur. Vérifie que Claude Code est ouvert avec le channel."
        }
        // "s" tells Claude (see server instructions) to answer in one go, without an interim reply.
        let id = "s\(Int(Date().timeIntervalSince1970 * 1000))"
        var photo: Data?
        if settings.sendPhoto, settings.source == .glasses,
           glasses.registration == .registered, glasses.cameraGranted {
            photo = await glassesPhoto(within: 6)
        }
        lastPhoto = photo.flatMap { UIImage(data: $0) }
        lines.append(Line(fromClaude: false, text: photo == nil ? text : "\(text) 📷"))
        do {
            try await channel.send(OutgoingAsk(id: id, text: text, image: photo?.base64EncodedString(), device: "glasses"))
        } catch {
            return "Je n'ai pas pu envoyer ta question à l'ordinateur."
        }
        let reply = await withCheckedContinuation { continuation in
            siriWaiters[id] = continuation
            DispatchQueue.main.asyncAfter(deadline: .now() + 22) { [weak self] in
                Task { @MainActor in self?.finishSiri(id, nil) }
            }
        }
        return reply ?? "Claude travaille encore. Sa réponse sera dans l'appli."
    }

    private func finishSiri(_ id: String, _ text: String?) {
        siriWaiters.removeValue(forKey: id)?.resume(returning: text)
    }

    private func connectedSoon() async -> Bool {
        if channel.status != .connected { channel.nudge() }
        for _ in 0..<50 where channel.status != .connected {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return channel.status == .connected
    }

    /// The glasses photo, or nil if it takes longer than Siri can wait.
    private func glassesPhoto(within seconds: TimeInterval) async -> Data? {
        finishPhoto(nil)
        return await withCheckedContinuation { continuation in
            photoWaiter = continuation
            Task { finishPhoto(await glasses.photoForQuestion()) }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                Task { @MainActor in self?.finishPhoto(nil) }
            }
        }
    }

    private func finishPhoto(_ data: Data?) {
        let waiter = photoWaiter
        photoWaiter = nil
        waiter?.resume(returning: data)
    }

    // MARK: Audio

    /// Keep the glasses out of hands-free "call" mode unless we are listening or speaking.
    /// The short delay avoids dropping the link between a reply and the next listen.
    private func audioFollowsPhase() {
        audioRelease?.cancel()
        switch phase {
        case .listening, .speaking:
            audioRelease = nil
        case .idle, .sending, .waiting:
            audioRelease = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, !Task.isCancelled, !self.listener.isListening, !self.speaker.isSpeaking else { return }
                AudioSession.release()
            }
        }
    }
}
