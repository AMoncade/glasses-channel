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
    /// Set when the video stream fails for lack of the glasses' Wi-Fi (e.g. a free Apple ID
    /// cannot get the Hotspot capability). Photos then go through the standalone Photo path.
    @Published private(set) var wifiVideoUnavailable = false
    @Published private(set) var stillState = "arrêtée"
    @Published var lastError: String?

    /// False when Wearables.configure() failed; nothing else here is usable then.
    let available: Bool

    private var session: DeviceSession?
    private var camera: Camera?
    private var tokens = ListenerTokenBag()
    private var latestFrame: VideoFrame?
    private var latestFrameAt = Date.distantPast
    private var lastPreviewAt = Date.distantPast
    private var photoState: PhotoState = .stopped
    private var photoWaiter: CheckedContinuation<Data?, Never>?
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

    /// Where the last question's glasses photo came from, for the diagnostics screen.
    @Published private(set) var lastPhotoRoute = "—"

    /// A photo of what the user sees: a fresh video frame when the stream runs, otherwise a
    /// still from the standalone Photo capability (which may work without the glasses' Wi-Fi;
    /// Meta's docs do not say, so phase 3 finds out).
    func photoForQuestion() async -> Data? {
        if camera == nil, registration == .registered {
            // Not started yet (or stopped): start it now rather than send no photo.
            startCamera()
            for _ in 0..<40 where camera == nil {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        if let jpeg = snapshotJPEG() {
            lastPhotoRoute = "vidéo des lunettes"
            return jpeg
        }
        let still = await captureStill()
        lastPhotoRoute = still == nil ? "aucune (vidéo et photo seule ont échoué)" : "photo seule des lunettes"
        return still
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
                Task { @MainActor in self?.streamFailed(error) }
            }.store(in: tokens)

            let photo = cam.photo
            photo.statePublisher.listen { [weak self] state in
                Task { @MainActor in self?.photoChanged(state) }
            }.store(in: tokens)
            photo.photoDataPublisher.listen { [weak self] capture in
                Task { @MainActor in self?.finishStill(PhoneCamera.shrink(capture.imageData)) }
            }.store(in: tokens)
            photo.errorPublisher.listen { [weak self] error in
                Task { @MainActor in
                    self?.lastError = "Photo des lunettes : \(error.description)"
                    self?.finishStill(nil)
                }
            }.store(in: tokens)

            stream.start()
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func streamFailed(_ error: StreamError) {
        if case .deviceNotConnected = error {
            // No Wi-Fi link to the glasses: free the camera for standalone photos.
            wifiVideoUnavailable = true
            camera?.stream.stop()
            lastError = "Vidéo des lunettes indisponible (leur Wi-Fi). Les photos passeront par la photo seule, si elle marche."
        } else {
            lastError = error.description
        }
    }

    private func photoChanged(_ state: PhotoState) {
        photoState = state
        switch state {
        case .stopped: stillState = "arrêtée"
        case .starting: stillState = "démarrage…"
        case .started: stillState = "prête"
        case .stopping: stillState = "arrêt…"
        @unknown default: stillState = "inconnue"
        }
    }

    private func captureStill(timeout: TimeInterval = 20) async -> Data? {
        guard let cam = camera else { return nil }
        let photo = cam.photo
        if photoState != .started {
            // Video and stills compete for the camera.
            cam.stream.stop()
            photo.start()
            for _ in 0..<40 where photoState != .started {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            guard photoState == .started else {
                lastError = "La photo seule des lunettes n'a pas démarré (état : \(stillState))."
                return nil
            }
        }
        finishStill(nil) // never leave an older waiter hanging
        return await withCheckedContinuation { continuation in
            photoWaiter = continuation
            photo.capturePhoto(resolution: .medium, quality: .medium)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                Task { @MainActor in self?.finishStill(nil) }
            }
        }
    }

    private func finishStill(_ data: Data?) {
        let waiter = photoWaiter
        photoWaiter = nil
        waiter?.resume(returning: data)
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
        finishStill(nil)
        photoState = .stopped
        stillState = "arrêtée"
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
