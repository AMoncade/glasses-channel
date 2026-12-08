import AVFoundation
import Speech

/// Record and play at once, through the glasses when they are connected over Bluetooth.
///
/// The glasses' microphone is a Bluetooth hands-free (HFP) link: while this session is active
/// the glasses behave as if a phone call were on, and "Hey Meta" asks to hang up first. So the
/// session is only active while listening or speaking, and released soon after.
@MainActor
enum AudioSession {
    static func configure() {
        do {
            try AVAudioSession.sharedInstance().setCategory(
                .playAndRecord, mode: .default, options: [.allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker])
        } catch {
            NSLog("[GlassesChannel] audio category: \(error.localizedDescription)")
        }
    }

    /// Turn the session on and, when the glasses' microphone is there, wait (up to ~1 s) until
    /// it is the input, so speech recognition taps the right microphone.
    static func activate() async {
        guard turnOn() else { return }
        let session = AVAudioSession.sharedInstance()
        guard let headset = session.availableInputs?.first(where: { $0.portType == .bluetoothHFP }) else { return }
        try? session.setPreferredInput(headset)
        for _ in 0..<10 where !usesHeadset(session) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// Turn the session on without waiting for the route (enough to speak).
    @discardableResult
    static func turnOn() -> Bool {
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            return true
        } catch {
            NSLog("[GlassesChannel] audio on: \(error.localizedDescription)")
            return false
        }
    }

    static func release() {
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            NSLog("[GlassesChannel] audio off: \(error.localizedDescription)")
        }
    }

    private static func usesHeadset(_ session: AVAudioSession) -> Bool {
        session.currentRoute.inputs.contains { $0.portType == .bluetoothHFP }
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

    func say(_ text: String, language: String, then whenDone: (() -> Void)? = nil) {
        let utterance = AVSpeechUtterance(string: Self.spoken(text))
        utterance.voice = AVSpeechSynthesisVoice(language: language) ?? AVSpeechSynthesisVoice(language: String(language.prefix(2)))
        self.whenDone = whenDone
        synthesizer.speak(utterance)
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
