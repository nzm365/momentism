import AppKit
import MomentismCore
import SwiftUI

struct MomentismApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var device = DeviceController.shared
    @ObservedObject private var presets = PresetStore.shared

    var body: some Scene {
        Window("Momentism", id: mainWindowID) {
            ContentView()
                .environmentObject(device)
                .environmentObject(presets)
        }
        .defaultSize(width: 780, height: 590)
        .windowResizability(.contentMinSize)
        .presentedAtEveryLaunch()

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(device)
        } label: {
            MenuBarLabel()
        }
    }
}

let mainWindowID = "main"

/// SwiftUI の外（AppDelegate）からメインウィンドウを開くための口。
/// ウィンドウを開く操作は SwiftUI の環境からしか取れないので、起動時に必ず作られる
/// メニューバーのアイコンに取っておいてもらう。
enum MainWindow {
    static var open: (() -> Void)?
}

private struct MenuBarLabel: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = MainWindow.open = { openWindow(id: mainWindowID) }
        // テンプレート画像なので、メニューバーの明暗には macOS が合わせる
        Image(systemName: "headphones")
    }
}

private extension Scene {
    /// 前回ウィンドウを閉じたまま終了していても、起動したら必ずウィンドウを出す。
    /// 何もしないと macOS が「閉じていた」ことを覚えていて、メニューバーのアイコンだけで始まる。
    /// macOS 14 にはこの指定が無いので、`AppDelegate` が起動後にウィンドウの有無を見て開く。
    func presentedAtEveryLaunch() -> some Scene {
        if #available(macOS 15.0, *) {
            return defaultLaunchBehavior(.presented).restorationBehavior(.disabled)
        } else {
            return self
        }
    }
}

/// メニューバーのアイコンから出るメニュー。
private struct MenuBarContent: View {
    @EnvironmentObject private var device: DeviceController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(summary)
        Divider()
        Button("Open") {
            NSApp.setActivationPolicy(.regular)
            openWindow(id: mainWindowID)
            NSApp.activate(ignoringOtherApps: true)
        }
        if device.state.status == .paused {
            Button("Connect") { device.setConnection(true) }
        } else {
            Button("Disconnect") { device.setConnection(false) }
        }
        Divider()
        Button("Quit") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var summary: String {
        let state = device.state
        guard state.connected else { return loc("Not connected") }
        guard let battery = state.battery else { return state.name }
        return "\(state.name) — \(battery)%"
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        DeviceController.shared.start()

        let center = NotificationCenter.default
        // ウィンドウを閉じても終了せず、メニューバーに残る。その間は Dock からも消える
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow, Self.isMainWindow(window) else { return }
            DispatchQueue.main.async {
                if !NSApp.windows.contains(where: { Self.isMainWindow($0) && $0.isVisible }) {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow, Self.isMainWindow(window) else { return }
            if NSApp.activationPolicy() != .regular {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
            }
            // 開くたびに最新の状態を読み直す
            DeviceController.shared.refresh()
        }

        // ログイン時に自動で起動されたときは、ウィンドウを出さずにメニューバーだけで始める
        if Self.launchedAsLoginItem || CommandLine.arguments.contains("--hidden") {
            DispatchQueue.main.async {
                NSApp.windows.filter(Self.isMainWindow).forEach { $0.close() }
            }
        } else {
            // ふつうに起動したのにウィンドウが出ていなければ開く（macOS 14 や、macOS が起動を
            // 「ファイルを開く」と解釈した場合）
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Self.showMainWindowIfMissing() }
        }
    }

    /// Dock のアイコンを押されたとき。ウィンドウが無ければ開く。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        Self.showMainWindowIfMissing()
        return true
    }

    private static func showMainWindowIfMissing() {
        if NSApp.windows.contains(where: { isMainWindow($0) && $0.isVisible }) { return }
        NSApp.setActivationPolicy(.regular)
        MainWindow.open?()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        DeviceController.shared.shutdown()
    }

    private static func isMainWindow(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue.hasPrefix(mainWindowID) == true
    }

    private static var launchedAsLoginItem: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

/// 訳した文言。キーは英語の文言そのもの（`Resources/ja.lproj/Localizable.strings`）。
func loc(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}

/// `%@` や `%d` 入りの文言を訳して、値を入れる。
func loc(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: NSLocalizedString(key, comment: ""), arguments: arguments)
}
