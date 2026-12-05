// メインウィンドウ。システム設定と同じく、左にページの一覧、右に選んだページの設定を並べる。

import AppKit
import MomentismCore
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case noise, sound, calls, headphones, app

    /// 最初に開くページ。`--page=1` のように番号で選べる（Windows 版と同じ並び）。
    static var initial: Page {
        guard let index = argument("--page=").flatMap({ Int($0) }), allCases.indices.contains(index) else { return .noise }
        return allCases[index]
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .noise: return loc("Noise control")
        case .sound: return loc("Sound")
        case .calls: return loc("Wearing & calls")
        case .headphones: return loc("Headphones")
        case .app: return loc("App")
        }
    }

    var symbol: String {
        switch self {
        case .noise: return "waveform.badge.minus"
        case .sound: return "speaker.wave.2.fill"
        case .calls: return "phone.fill"
        case .headphones: return "headphones"
        case .app: return "gearshape.fill"
        }
    }

}

struct ContentView: View {
    @EnvironmentObject private var device: DeviceController
    @State var page: Page = .initial

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: Binding(get: { page }, set: { page = $0 ?? page })) { page in
                Label(page.title, systemImage: page.symbol)
                .tag(page)
            }
            .safeAreaInset(edge: .top) { DeviceHeader() }
            // システム設定と同じく、サイドバーは常に出しておく
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
        } detail: {
            PageView(page: page)
                .navigationTitle(page.title)
                // ツールバーの中身が空になると、macOS はタイトルバーを以前の世代の低い帯に戻す。
                // 今の世代の高いツールバーと大きなタイトルを保つために、見えない項目を 1 つ置く。
                // 項目の後ろに付くガラスの下地は消す（消さないと細い線として見える）。
                .toolbar {
                    if #available(macOS 26.0, *) {
                        ToolbarItem(placement: .primaryAction) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                            .sharedBackgroundVisibility(.hidden)
                    }
                }
        }
        .frame(minWidth: 700, minHeight: 440)
    }
}

/// サイドバーの上端: 機器の名前、接続の状態、バッテリー。
private struct DeviceHeader: View {
    @EnvironmentObject private var device: DeviceController

    var body: some View {
        let state = device.state
        HStack(spacing: 10) {
            Circle()
                .fill(.quaternary)
                .frame(width: 40, height: 40)
                .overlay {
                    Image(systemName: "headphones")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(state.connected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(state.connected && !state.name.isEmpty ? state.name : "MOMENTUM")
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(state.connected ? "Connected" : "Not connected")
                    if state.connected, let battery = state.battery {
                        Text(verbatim: "·")
                        Image(systemName: batterySymbol(battery, charging: state.charging == true))
                        Text(verbatim: "\(battery)%")
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private func batterySymbol(_ level: UInt8, charging: Bool) -> String {
        if charging { return "battery.100percent.bolt" }
        switch level {
        case 88...: return "battery.100percent"
        case 63...: return "battery.75percent"
        case 38...: return "battery.50percent"
        case 13...: return "battery.25percent"
        default: return "battery.0percent"
        }
    }
}

private struct PageView: View {
    @EnvironmentObject private var device: DeviceController
    let page: Page

    var body: some View {
        if page != .app, !device.state.connected {
            NotConnectedView()
        } else {
            Form {
                switch page {
                case .noise: NoisePage()
                case .sound: SoundPage()
                case .calls: CallsPage()
                case .headphones: HeadphonesPage()
                case .app: AppPage()
                }
            }
            .formStyle(.grouped)
        }
    }
}

/// つながっていないときに、設定の代わりに出す案内と操作。
private struct NotConnectedView: View {
    @EnvironmentObject private var device: DeviceController

    var body: some View {
        let status = device.state.status
        ContentUnavailableView {
            Label {
                Text(status == .connecting ? "Connecting…" : "Not connected")
            } icon: {
                Image(systemName: "headphones")
            }
        } description: {
            Text(verbatim: status == .connecting ? loc("Settings appear here once the headphones are connected.") : statusText(status))
        } actions: {
            if status == .paused {
                Button("Connect") { device.setConnection(true) }
                    .buttonStyle(.borderedProminent)
            } else {
                if status == .denied {
                    Button("Open Bluetooth Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                Button("Reconnect") { device.refresh() }
                    .buttonStyle(.borderedProminent)
                    .disabled(status == .connecting)
                Button("Stop trying") { device.setConnection(false) }
            }
        }
    }
}
