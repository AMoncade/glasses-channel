import SwiftUI

struct ContentView: View {
    @ObservedObject var assistant: Assistant
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                StatusBar(assistant: assistant)
                if let banner = assistant.banner {
                    Banner(text: banner) { assistant.banner = nil }
                }
                CameraPreview(assistant: assistant)
                Transcript(lines: assistant.lines, partial: assistant.partial)
                if let request = assistant.pendingPermission {
                    PermissionCard(request: request) { allow in assistant.answerPermission(allow: allow) }
                }
                TalkButton(phase: assistant.phase) { assistant.talk() }
            }
            .padding()
            .navigationTitle("Glasses Channel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Réglages")
            }
            .sheet(isPresented: $showSettings, onDismiss: { assistant.connect() }) {
                SettingsView(assistant: assistant, settings: assistant.settings,
                             glasses: assistant.glasses, channel: assistant.channel)
            }
            .onAppear {
                if !assistant.settings.isComplete { showSettings = true }
            }
        }
    }
}

private struct StatusBar: View {
    @ObservedObject var assistant: Assistant

    var body: some View {
        HStack {
            Label(assistant.channel.status.label, systemImage: "desktopcomputer")
                .foregroundStyle(assistant.channel.status == .connected ? Color.green : Color.orange)
            Spacer()
            Label(assistant.glasses.isStreaming ? "Lunettes en direct" : assistant.glasses.registrationLabel,
                  systemImage: "eyeglasses")
                .foregroundStyle(assistant.glasses.isStreaming ? Color.green : Color.secondary)
        }
        .font(.footnote)
        .lineLimit(1)
    }
}

private struct Banner: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            Text(text).font(.footnote)
            Spacer()
            Button(action: dismiss) { Image(systemName: "xmark") }
        }
        .padding(10)
        .background(.orange.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct CameraPreview: View {
    @ObservedObject var assistant: Assistant

    var body: some View {
        let image = assistant.glasses.preview ?? assistant.lastPhoto
        ZStack {
            RoundedRectangle(cornerRadius: 14).fill(.quaternary)
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            } else {
                Text(placeholder).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
            }
        }
        .frame(maxHeight: 220)
    }

    private var placeholder: String {
        switch assistant.settings.source {
        case .glasses: return "Caméra des lunettes : \(assistant.glasses.streamState)"
        case .phone: return "Caméra du téléphone : une photo est prise à chaque question"
        case .none: return "Pas de photo"
        }
    }
}

private struct Transcript: View {
    let lines: [Assistant.Line]
    let partial: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(lines) { line in
                        Text(line.text)
                            .padding(8)
                            .background(line.fromClaude ? Color.blue.opacity(0.12) : Color.gray.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 10))
                            .frame(maxWidth: .infinity, alignment: line.fromClaude ? .leading : .trailing)
                            .id(line.id)
                    }
                    if !partial.isEmpty {
                        Text(partial).italic().foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
            .onChange(of: lines) { _, new in
                if let last = new.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }
}

private struct PermissionCard: View {
    let request: ServerMessage
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Claude demande la permission").font(.headline)
            Text("\(request.tool_name ?? "") — \(request.description ?? "")").font(.subheadline)
            if let preview = request.input_preview, !preview.isEmpty {
                Text(preview).font(.caption.monospaced()).lineLimit(4).foregroundStyle(.secondary)
            }
            HStack {
                Button("Refuser", role: .destructive) { answer(false) }.buttonStyle(.bordered)
                Spacer()
                Button("Autoriser") { answer(true) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(.yellow.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct TalkButton: View {
    let phase: Assistant.Phase
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 64)
        }
        .buttonStyle(.borderedProminent)
        .tint(phase == .listening ? Color.red : Color.accentColor)
    }

    private var title: String {
        switch phase {
        case .idle: return "Parler"
        case .listening: return "J'écoute… (toucher pour envoyer)"
        case .sending: return "Envoi…"
        case .waiting: return "Claude réfléchit…"
        case .speaking: return "Couper et parler"
        }
    }

    private var icon: String {
        switch phase {
        case .idle: return "mic.fill"
        case .listening: return "waveform"
        case .sending, .waiting: return "hourglass"
        case .speaking: return "speaker.wave.2.fill"
        }
    }
}

struct SettingsView: View {
    let assistant: Assistant
    @ObservedObject var settings: Settings
    @ObservedObject var glasses: Glasses
    @ObservedObject var channel: ChannelClient
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("wss://ton-pc.ton-reseau.ts.net/ws", text: $settings.serverURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("Jeton", text: $settings.token)
                    HStack {
                        Text(channel.status.label).font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("Se connecter") { assistant.connect() }.disabled(!settings.isComplete)
                    }
                } header: {
                    Text("Ordinateur")
                } footer: {
                    Text("Sur le PC : `npm run pair` dans le dossier server affiche un code QR. Scanne-le avec l'appareil photo de l'iPhone : l'appli remplit ces deux champs. Tailscale doit être connecté sur ce téléphone.")
                }

                Section("Lunettes") {
                    LabeledContent("État", value: glasses.registrationLabel)
                    LabeledContent("Caméra", value: glasses.streamState)
                    if glasses.registration != .registered {
                        Button("Relier les lunettes (ouvre Meta AI)") { glasses.register() }
                            .disabled(!glasses.available)
                    } else {
                        if !glasses.cameraGranted {
                            Button("Autoriser la caméra (ouvre Meta AI)") { glasses.requestCameraPermission() }
                        }
                        Button("Démarrer la caméra des lunettes") { glasses.startCamera() }
                        Button("Délier les lunettes", role: .destructive) { glasses.unregister() }
                    }
                }

                Section("Photo") {
                    Picker("Source", selection: $settings.source) {
                        ForEach(PhotoSource.allCases) { Text($0.label).tag($0) }
                    }
                    .onChange(of: settings.source) { _, _ in assistant.applySource() }
                    Toggle("Joindre une photo à chaque question", isOn: $settings.sendPhoto)
                }

                Section {
                    Picker("Langue", selection: $settings.language) {
                        ForEach(Settings.languages) { Text($0.name).tag($0.id) }
                    }
                    Picker("Voix de Claude", selection: $settings.voiceID) {
                        Text("Automatique (la meilleure)").tag("")
                        ForEach(Speaker.voices(for: settings.language), id: \.identifier) { voice in
                            Text("\(voice.name) (\(Speaker.qualityLabel(voice)))").tag(voice.identifier)
                        }
                    }
                    Button("Écouter la voix") { assistant.sampleVoice() }
                    Toggle("Écoute continue après chaque réponse", isOn: $settings.continuousListening)
                } header: {
                    Text("Voix")
                } footer: {
                    Text("Pour une voix plus naturelle : Réglages de l'iPhone → Accessibilité → Contenu énoncé → Voix → Français (Canada), puis télécharge une voix « améliorée » ou « premium ». Elle apparaîtra ici.")
                }

                Section {
                    LabeledContent("Session", value: glasses.sessionState)
                    LabeledContent("Vidéo", value: glasses.streamState)
                    LabeledContent("Wi-Fi des lunettes", value: glasses.wifiVideoUnavailable ? "indisponible" : "pas de problème vu")
                    LabeledContent("Photo seule", value: glasses.stillState)
                    LabeledContent("Dernière photo", value: glasses.lastPhotoRoute)
                    LabeledContent("Caméra autorisée", value: glasses.cameraGranted ? "oui" : "non")
                    LabeledContent("Lunettes vues", value: "\(glasses.deviceCount)")
                    if let error = glasses.lastError {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Diagnostic")
                } footer: {
                    Text("Fais une capture d'écran de cette section pendant les essais.")
                }

                Section {
                    LabeledContent("Version", value: Settings.buildDescription)
                    Link("Code source", destination: URL(string: "https://github.com/AMoncade/glasses-channel")!)
                }
            }
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("OK") { dismiss() }
            }
        }
    }
}
