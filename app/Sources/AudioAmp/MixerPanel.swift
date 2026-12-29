import AppKit
import SwiftUI
import VolumeLogic

struct MixerPanel: View {
    @ObservedObject var mixer: Mixer
    @State private var showsSettings: Bool

    init(mixer: Mixer, showsSettings: Bool = false) {
        self.mixer = mixer
        _showsSettings = State(initialValue: showsSettings)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LevelRow(
                title: mixer.deviceName, value: mixer.level, maximum: mixer.maximum, isMuted: mixer.isMuted,
                isDimmed: false, onChange: mixer.setLevel, onMute: mixer.toggleMute
            ) {
                Image(systemName: "hifispeaker.fill").font(.title3).foregroundStyle(.secondary)
            }
            Divider()
            apps
            notice
            Divider()
            footer
            if showsSettings { SettingsSection(mixer: mixer) }
        }
        .padding(14)
        .frame(width: 330)
        .onAppear { mixer.panelOpened() }
    }

    @ViewBuilder private var apps: some View {
        if mixer.rows.isEmpty {
            Text("Apps appear here when they play sound.")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(.vertical, 8)
        } else {
            let list = VStack(spacing: 12) {
                ForEach(mixer.rows) { row in
                    LevelRow(
                        title: row.name, value: row.gain, maximum: mixer.maximum, isMuted: row.isMuted,
                        isDimmed: !row.isPlaying, onChange: { mixer.setGain($0, for: row.id) },
                        onMute: { mixer.toggleMute(row.id) }
                    ) {
                        Image(nsImage: row.icon).resizable().scaledToFit()
                    }
                }
            }
            if mixer.rows.count > 6 { ScrollView { list }.frame(height: 340) } else { list }
        }
    }

    @ViewBuilder private var notice: some View {
        switch mixer.status {
        case .waitingForAudio:
            Notice(text: "No audio is reaching AudioAmp yet. If an app is playing, allow AudioAmp under System Audio Recording.",
                   button: "Open Settings") { SystemSettings.open("Privacy_ScreenCapture") }
        case .failed(let message):
            Notice(text: "\(message). Apps are playing at their normal volume.", button: "Retry") { mixer.panelOpened() }
        case .idle, .active:
            EmptyView()
        }
    }

    private var footer: some View {
        HStack {
            Button { showsSettings.toggle() } label: {
                Label("Settings", systemImage: showsSettings ? "chevron.down" : "chevron.right")
            }
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
        }
        .buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
    }
}

private struct LevelRow<Icon: View>: View {
    let title: String
    let value: Float
    let maximum: Float
    let isMuted: Bool
    let isDimmed: Bool
    let onChange: (Float) -> Void
    let onMute: () -> Void
    @ViewBuilder let icon: Icon

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 26, height: 26).opacity(isDimmed ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(title).lineLimit(1).foregroundStyle(isDimmed ? .secondary : .primary)
                    Spacer()
                    Button(value.percent) { onChange(1) }
                        .buttonStyle(.plain).monospacedDigit()
                        .foregroundStyle(value > 1 ? .orange : .secondary)
                        .help("Set to 100%").accessibilityLabel("Set \(title) to 100%")
                }
                .font(.callout)
                LevelSlider(title: title, value: value, maximum: maximum, onChange: onChange)
                    .opacity(isMuted ? 0.4 : 1)
            }
            Button(action: onMute) {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 22, height: 22)
            }
            .buttonStyle(.plain).foregroundStyle(isMuted ? .red : .secondary)
            .help(isMuted ? "Unmute" : "Mute").accessibilityLabel(isMuted ? "Unmute \(title)" : "Mute \(title)")
        }
    }
}

private struct SettingsSection: View {
    @ObservedObject var mixer: Mixer
    @State private var maximumPercent = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Maximum volume")
                Spacer()
                TextField("Maximum volume", value: $maximumPercent, format: .number.grouping(.never))
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 52)
                    .onSubmit(commit)
                Text("%")
                Stepper("Maximum volume", value: $maximumPercent, in: 100...400, step: 25, onEditingChanged: { editing in
                    if !editing { commit() }
                }).labelsHidden()
            }
            .help("100% to 400%. Louder settings compress loud audio more.")
            Toggle("Volume keys continue past 100%", isOn: Binding(get: { mixer.keysEnabled }, set: mixer.setKeysEnabled))
            if mixer.keysNeedPermission {
                Notice(text: "Allow AudioAmp under Accessibility, then reopen this panel.", button: "Open Settings") {
                    SystemSettings.open("Privacy_Accessibility")
                }
            }
            Toggle("Launch at login", isOn: Binding(get: { mixer.launchesAtLogin }, set: mixer.setLaunchesAtLogin))
            if let error = mixer.settingsError { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .font(.callout)
        .onAppear { maximumPercent = Int((mixer.maximum * 100).rounded()) }
        .onDisappear(perform: commit)
    }

    private func commit() {
        mixer.setMaximum(Float(maximumPercent) / 100)
        maximumPercent = Int((mixer.maximum * 100).rounded())
    }
}

private struct Notice: View {
    let text: String
    let button: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(button, action: action).controlSize(.small)
        }
        .padding(8)
        .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
    }
}

enum SystemSettings {
    static func open(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}
