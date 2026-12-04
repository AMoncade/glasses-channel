import MWDATCamera
import MWDATCore
import SwiftUI
import UIKit

/// The glasses, through Meta's Wearables Device Access Toolkit: registration with Meta AI,
/// camera permission, and a live camera stream whose latest frame becomes the question's photo.
@MainActor
final class Glasses: ObservableObject {
    @Published private(set) var registration: RegistrationState = .unavailable
    @Published private(set) var deviceCount = 0
    @Published private(set) var cameraGranted = false
    @Published private(set) var sessionState = "arrêtée"
    @Published private(set) var streamState = "arrêtée"
    @Published private(set) var isStreaming = false
    @Published private(set) var preview: UIImage?
    @Published var lastError: String?

    /// False when Wearables.configure() failed; nothing else here is usable then.
    let available: Bool

    private var session: DeviceSession?
    private var camera: Camera?
    private var tokens = ListenerTokenBag()
    private var latestFrame: VideoFrame?
    private var latestFrameAt = Date.distantPast
    private var lastPreviewAt = Date.distantPast
    private var watchers: [Task<Void, Never>] = []

    init(available: Bool) {
        self.available = available
        guard available else { return }
        let wearables = Wearables.shared
        registration = wearables.registrationState
        deviceCount = wearables.devices.count
        watchers.append(Task { [weak self] in
            for await state in wearables.registrationStateStream() {
                self?.registration = state
                if state == .registered { await self?.refreshCameraPermission() }
            }
        })
        watchers.append(Task { [weak self] in
            for await devices in wearables.devicesStream() {
                self?.deviceCount = devices.count
            }
        })
    }

    var registrationLabel: String {
        guard available else { return "Kit Meta indisponible" }
        switch registration {
        case .registered: return "Reliée à Meta AI"
        case .registering: return "Enregistrement…"
        case .available: return "Pas encore reliée"
        case .unavailable: return "Meta AI introuvable"
        @unknown default: return "État inconnu"
        }
    }

    // MARK: Registration and permission (both go through the Meta AI app)

    func register() {
        guard available else { return }
        Task {
            do {
                try await Wearables.shared.startRegistration()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    func unregister() {
        guard available else { return }
        stopCamera()
        Task {
            do {
                try await Wearables.shared.startUnregistration()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    func handle(url: URL) {
        guard available,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.queryItems?.contains(where: { $0.name == "metaWearablesAction" }) == true
        else { return }
        Task {
            do {
                _ = try await Wearables.shared.handleUrl(url)
                await refreshCameraPermission()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    func refreshCameraPermission() async {
        guard available else { return }
        do {
            cameraGranted = try await Wearables.shared.checkPermissionStatus(.camera) == .granted
        } catch {
            cameraGranted = false
        }
    }

    func requestCameraPermission() {
        guard available else { return }
        Task {
            do {
                cameraGranted = try await Wearables.shared.requestPermission(.camera) == .granted
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    // MARK: Camera stream

    func startCamera() {
        guard available, session == nil else { return }
        do {
            let wearables = Wearables.shared
            let s = try wearables.createSession(deviceSelector: AutoDeviceSelector(wearables: wearables))
            session = s
            s.statePublisher.listen { [weak self] state in
                Task { @MainActor in self?.sessionChanged(state) }
            }.store(in: tokens)
            s.errorPublisher.listen { [weak self] error in
                Task { @MainActor in self?.lastError = error.description }
            }.store(in: tokens)
            try s.start()
        } catch {
            lastError = error.localizedDescription
            cleanup()
        }
    }

    func stopCamera() {
        camera?.stop()
        session?.stop()
        cleanup()
    }

    /// The most recent frame as a JPEG, if it is fresh enough to describe what the user sees now.
    func snapshotJPEG(maxAge: TimeInterval = 3) -> Data? {
        guard let frame = latestFrame, Date().timeIntervalSince(latestFrameAt) <= maxAge,
              let image = frame.makeUIImage()
        else { return nil }
        return image.jpegData(compressionQuality: 0.7)
    }

    private func sessionChanged(_ state: DeviceSessionState) {
        sessionState = state.description
        switch state {
        case .started:
            if camera == nil { attachCamera() }
        case .stopped:
            cleanup()
        default:
            break
        }
    }

    private func attachCamera() {
        guard let s = session else { return }
        do {
            let config = StreamConfiguration(videoCodec: .raw, resolution: .high, frameRate: 15)
            guard let cam = try s.addCamera(config: config) else {
                lastError = "La session des lunettes n'est pas prête pour la caméra."
                return
            }
            camera = cam
            let stream = cam.stream
            stream.statePublisher.listen { [weak self] state in
                Task { @MainActor in self?.streamChanged(state) }
            }.store(in: tokens)
            stream.videoFramePublisher.listen { [weak self] frame in
                Task { @MainActor in self?.received(frame) }
            }.store(in: tokens)
            stream.errorPublisher.listen { [weak self] error in
                Task { @MainActor in self?.lastError = error.description }
            }.store(in: tokens)
            stream.start()
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func streamChanged(_ state: StreamState) {
        isStreaming = state == .streaming
        switch state {
        case .stopping: streamState = "arrêt…"
        case .stopped: streamState = "arrêtée"
        case .waitingForDevice: streamState = "attend les lunettes"
        case .starting: streamState = "démarrage…"
        case .streaming: streamState = "en direct"
        case .paused: streamState = "en pause"
        }
    }

    private func received(_ frame: VideoFrame) {
        latestFrame = frame
        latestFrameAt = Date()
        // A few preview updates per second are plenty and keep the main thread free.
        if latestFrameAt.timeIntervalSince(lastPreviewAt) > 0.25 {
            lastPreviewAt = latestFrameAt
            preview = frame.makeUIImage()
        }
    }

    private func cleanup() {
        tokens.clear()
        tokens = ListenerTokenBag()
        camera = nil
        session = nil
        latestFrame = nil
        preview = nil
        isStreaming = false
        streamState = "arrêtée"
        sessionState = "arrêtée"
    }
}
