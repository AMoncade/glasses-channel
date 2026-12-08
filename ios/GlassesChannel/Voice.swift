import AVFoundation
import Speech

/// Audio through the glasses when they are connected over Bluetooth.
///
/// Their microphone is a Bluetooth hands-free (HFP) link, i.e. phone-call audio: while it is
/// open the glasses act as if a call were on ("Hey Meta" asks to hang up) and sound is
/// call-quality. So it is opened only to listen; replies play as media (A2DP, full quality);
/// and the session is released soon after (see Assistant).
@MainActor
enum AudioSession {
    enum Use { case listen, speak }

    /// Set the session up for `use` and wait (up to ~1 s) for the route to follow.
    static func prepare(_ use: Use) async {
        let session = AVAudioSession.sharedInstance()
        do {
            switch use {
            case .listen:
                try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker])
            case .speak:
                try session.setCategory(.playback, mode: .spokenAudio, options: [])
            }
            try session.setActive(true)
        } catch {
            NSLog("[GlassesChannel] audio \(use): \(error.localizedDescription)")
            return
        }
        switch use {
        case .listen:
            // Speech recognition must tap the glasses' microphone, not the phone's.
            guard let headset = session.availableInputs?.first(where: { $0.portType == .bluetoothHFP }) else { return }
            try? session.setPreferredInput(headset)
            await waitUntil { session.currentRoute.inputs.contains { $0.portType == .bluetoothHFP } }
        case .speak:
            // Do not start talking into a call link that is closing.
            await waitUntil { !session.currentRoute.outputs.contains { $0.portType == .bluetoothHFP } }
        }
    }

    private static func waitUntil(_ done: () -> Bool) async {
        for _ in 0..<10 where !done() {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    static func release() {
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            NSLog("[GlassesChannel] audio off: \(error.localizedDescription)")
        }
    }
}

enum ListenError: LocalizedError {
    case notAllowed, unavailable, noMicrophone
    var errorDescription: String? {
        switch self {
        case .notAllowed: return "Micro ou reconnaissance vocale refusés dans Réglages."
        case .unavailable: return "La reconnaissance vocale n'est pas disponible pour cette langue."
        case .noMicrophone: return "Aucun micro disponible."
        }
    }
}

/// Apple speech recognition on the microphone (the glasses' microphone when they are the
/// Bluetooth headset). Ends the utterance after a short silence.
@MainActor
final class SpeechListener {
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private var latest = ""
    private var onFinish: ((String) -> Void)?
    var onPartial: ((String) -> Void)?
    private(set) var isListening = false

    static func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
        let microphone = await AVAudioApplication.requestRecordPermission()
        return speech && microphone
    }

    func start(locale: String, endSilence: TimeInterval = 1.4, onFinish: @escaping (String) -> Void) throws {
        stop(deliver: false)
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)), recognizer.isAvailable else {
            throw ListenError.unavailable
        }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw ListenError.noMicrophone }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        self.request = request
        latest = ""
        self.onFinish = onFinish

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        try engine.start()
        isListening = true

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let done = (result?.isFinal ?? false) || error != nil
            Task { @MainActor in
                guard let self, self.isListening else { return }
                if let text, !text.isEmpty {
                    self.latest = text
                    self.onPartial?(text)
                    self.armSilenceTimer(after: endSilence)
                }
                if done { self.stop(deliver: true) }
            }
        }
        // Give up if nothing is said at all.
        armSilenceTimer(after: 8)
    }

    func stop(deliver: Bool) {
        guard isListening else { return }
        isListening = false
        silenceTimer?.invalidate()
        silenceTimer = nil
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        let finish = onFinish
        onFinish = nil
        if deliver { finish?(latest.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private func armSilenceTimer(after seconds: TimeInterval) {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.stop(deliver: true) }
        }
    }
}

/// Reads Claude's replies aloud.
@MainActor
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var whenDone: (() -> Void)?

    var isSpeaking: Bool { synthesizer.isSpeaking }

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// `voiceID` empty means the best voice installed for `language`.
    func say(_ text: String, language: String, voiceID: String = "", then whenDone: (() -> Void)? = nil) {
        let utterance = AVSpeechUtterance(string: Self.spoken(text))
        utterance.voice = Self.voice(id: voiceID, language: language)
        self.whenDone = whenDone
        synthesizer.speak(utterance)
    }

    /// Installed voices for a language, best quality first (novelty voices left out). Better
    /// ("enhanced" / "premium") voices are downloaded in iOS Settings → Accessibility →
    /// Spoken Content → Voices; the default one is the robotic "compact" voice.
    static func voices(for language: String) -> [AVSpeechSynthesisVoice] {
        let all = AVSpeechSynthesisVoice.speechVoices().filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
        var matching = all.filter { $0.language == language }
        if matching.isEmpty { matching = all.filter { $0.language.hasPrefix(String(language.prefix(2))) } }
        return matching.sorted { ($0.quality.rawValue, $0.name) > ($1.quality.rawValue, $1.name) }
    }

    static func voice(id: String, language: String) -> AVSpeechSynthesisVoice? {
        if !id.isEmpty, let chosen = AVSpeechSynthesisVoice(identifier: id),
           chosen.language.prefix(2) == language.prefix(2) {
            return chosen
        }
        return voices(for: language).first ?? AVSpeechSynthesisVoice(language: language)
    }

    static func qualityLabel(_ voice: AVSpeechSynthesisVoice) -> String {
        if voice.quality == .premium { return "premium" }
        if voice.quality == .enhanced { return "améliorée" }
        return "de base"
    }

    func stop() {
        whenDone = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard !self.synthesizer.isSpeaking else { return }
            let done = self.whenDone
            self.whenDone = nil
            done?()
        }
    }

    /// Claude is told to answer in plain sentences; strip any markdown that slips through.
    nonisolated static func spoken(_ text: String) -> String {
        var t = text
        t = t.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?m)^\s*([-*•]|\d+\.)\s+"#, with: "", options: .regularExpression)
        for mark in ["**", "__", "`", "#"] { t = t.replacingOccurrences(of: mark, with: "") }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
