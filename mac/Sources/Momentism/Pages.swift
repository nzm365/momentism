import MomentismCore
import ServiceManagement
import SwiftUI

// ---- ノイズコントロール ----
struct NoisePage: View {
    @EnvironmentObject private var device: DeviceController
    @State private var level: Double = 50

    var body: some View {
        let state = device.state
        let anc = state.toggle(.anc)
        Section {
            FeatureToggle(feature: .anc, title: "Noise control", detail: "Slide between cancelling noise and letting sound in")
            // ノイズキャンセリングと外音取り込みは、ヘッドホンの中では 1 つの値（0〜100）。
            // 0 がいちばん強いノイズキャンセリング、100 が外音をそのまま通す状態なので、1 本の軸で見せる。
            // 中央（50）から左へ寄せた分をノイズキャンセリング、右へ寄せた分を外音取り込みの強さとして出す。
            if let transparency = state.transparency {
                VStack(spacing: 6) {
                    CommitSlider(value: Double(transparency), range: 0...100, step: nil, draft: $level) {
                        // 5 刻みにそろえる（中央にも止めやすくなる）
                        level = ($0 / 5).rounded() * 5
                        device.set(.transparency(UInt8(level)))
                    }
                    .labelsHidden()
                    HStack {
                        Text(verbatim: loc("Noise cancellation %d%%", max(0, Int(((50 - level) * 2).rounded()))))
                            .foregroundStyle(level < 50 ? .primary : .tertiary)
                        Spacer()
                        Text(verbatim: loc("Transparency %d%%", max(0, Int(((level - 50) * 2).rounded()))))
                            .foregroundStyle(level > 50 ? .primary : .tertiary)
                    }
                    .font(.subheadline)
                }
                .disabled(anc == false)
            }
        }
        if state.modes[1...].contains(where: { $0 != nil }) {
            Section {
                modeToggle(3, "Adaptive", detail: "Adjusts automatically to the noise around you")
                modeToggle(1, "Wind noise reduction")
            }
        }
    }

    private func modeToggle(_ mode: Int, _ title: LocalizedStringKey, detail: LocalizedStringKey? = nil) -> some View {
        Toggle(isOn: Binding(get: { (device.state.modes[mode] ?? 0) != 0 }, set: { device.set(.mode(UInt8(mode), $0)) })) {
            Text(title)
            if let detail { Text(detail) }
        }
    }
}

// ---- サウンド ----
struct SoundPage: View {
    @EnvironmentObject private var device: DeviceController

    var body: some View {
        let state = device.state
        Section {
            FeatureToggle(feature: .bassBoost, title: "Bass boost", detail: "Emphasizes low frequencies")
            FeatureToggle(feature: .spatialAudio, title: "Spatial audio", detail: "Makes the sound feel like it surrounds you")
            FeatureToggle(feature: .headTracking, title: "Head tracking",
                          detail: "Keeps the sound in place when you turn your head; needs spatial audio",
                          enabled: state.toggle(.spatialAudio) != false)
        }
        // この画面は 8 バンド前提。機種が違えば出さない
        if state.eqGains.count == Presets.bands, let range = state.eqRange {
            Section {
                EqualizerView(gains: state.eqGains, range: range, frequencies: state.eqFrequencies)
            } header: {
                Text("Equalizer")
            } footer: {
                Footnote("Gains are in dB, frequencies in Hz. The presets that come with the app are its own.")
            }
        }
    }
}

// ---- 装着と通話 ----
struct CallsPage: View {
    @EnvironmentObject private var device: DeviceController
    @State private var sidetone: Double = 0

    var body: some View {
        let state = device.state
        let onHead = state.toggle(.onHead) != false
        Section {
            FeatureToggle(feature: .onHead, title: "On-head detection",
                          detail: "Detects when the headphones are worn; needed for Smart Pause and auto answer")
            FeatureToggle(feature: .smartPause, title: "Smart Pause",
                          detail: "Pauses when you take the headphones off and resumes when you put them back on", enabled: onHead)
            FeatureToggle(feature: .autoAnswer, title: "Auto answer", detail: "Answers calls when you put the headphones on", enabled: onHead)
        }
        Section {
            FeatureToggle(feature: .comfortCall, title: "Comfort Call")
            if let level = state.sidetone {
                LabeledContent {
                    HStack(spacing: 8) {
                        CommitSlider(value: Double(level), range: 0...Double(sidetoneMax), step: 1, draft: $sidetone) {
                            device.set(.sidetone(UInt8($0.rounded())))
                        }
                        .labelsHidden()
                        .frame(width: 160)
                        Text(verbatim: "\(Int(sidetone.rounded()))")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 14, alignment: .trailing)
                    }
                } label: {
                    Text("Transparency during calls")
                    Text("How much of your own voice and surroundings you hear on a call (0 is off)")
                }
            }
        }
    }
}

// ---- 本体 ----
struct HeadphonesPage: View {
    @EnvironmentObject private var device: DeviceController

    var body: some View {
        let state = device.state
        Section {
            if let seconds = state.autoOffSeconds {
                Picker(selection: Binding(get: { seconds }, set: { device.set(.autoOff($0)) })) {
                    ForEach(autoOffChoices, id: \.self) { Text(verbatim: autoOffText($0)).tag($0) }
                    // 一覧に無い秒数（他のアプリで設定された値）は、その値のまま見せる
                    if !autoOffChoices.contains(seconds) {
                        Text(verbatim: autoOffText(seconds)).tag(seconds)
                    }
                } label: {
                    Text("Auto power off")
                    Text("Turns the headphones off after they have been idle this long")
                }
            }
            if let mode = state.promptMode {
                Picker(selection: Binding(get: { mode }, set: { device.set(.promptMode($0)) })) {
                    Text("Off").tag(UInt8(0))
                    Text("Tones only").tag(UInt8(1))
                    Text("Tones and voice").tag(UInt8(2))
                } label: {
                    Text("Tones and voice prompts")
                    Text("Sounds the headphones play for power, pairing and touch controls")
                }
            }
            FeatureToggle(feature: .touchLock, title: "Lock touch controls", detail: "Ignores taps and swipes on the ear cup")
            FeatureToggle(feature: .batteryProtection, title: "Battery protection")
        }
        Section {
            if !state.name.isEmpty { LabeledContent("Name") { Text(verbatim: state.name) } }
            if !state.model.isEmpty { LabeledContent("Model") { Text(verbatim: state.model) } }
            if !state.firmware.isEmpty { LabeledContent("Firmware") { Text(verbatim: state.firmware) } }
            if let codec = codecText(state) { LabeledContent("Codec") { Text(verbatim: codec) } }
            if let battery = state.battery {
                LabeledContent("Battery") {
                    Text(verbatim: state.charging == true ? loc("%d%% (charging)", Int(battery)) : "\(battery)%")
                }
            }
        } footer: {
            HStack {
                Spacer()
                Button("Disconnect") { device.setConnection(false) }
            }
            .padding(.top, 6)
        }
    }
}

// ---- アプリ ----
struct AppPage: View {
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?

    var body: some View {
        Section {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Momentism")
                        .font(.title3.weight(.semibold))
                    Text(verbatim: loc("Version %@", Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        } footer: {
            Footnote("Momentism is unofficial software. It is not affiliated with Sennheiser or Sonova.")
        }
        Section {
            Toggle(isOn: Binding(get: { opensAtLogin }, set: setOpensAtLogin)) {
                Text("Open at login")
                Text("Starts in the menu bar when you log in")
            }
        } footer: {
            if let loginItemError {
                Text(verbatim: loginItemError)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func setOpensAtLogin(_ on: Bool) {
        loginItemError = nil
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            Log.write("login item: \(error.localizedDescription)")
            loginItemError = loc("Couldn't change the setting: %@", error.localizedDescription)
        }
        let status = SMAppService.mainApp.status
        opensAtLogin = status == .enabled
        // 登録はできたが、利用者がシステム設定で止めている
        if on, status == .requiresApproval {
            loginItemError = loc("Allow Momentism under General > Login Items in System Settings.")
        }
    }
}
