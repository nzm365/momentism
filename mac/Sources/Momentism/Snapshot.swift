// 画面の確認用（`--snapshot=<フォルダ>`）。Bluetooth にはつながず、見本の状態で各ページを描いて
// PNG に書き出す。デスクトップは撮らない。アプリ自身のビューを画像にするだけ。

import AppKit
import MomentismCore
import SwiftUI

enum Snapshot {
    static func sampleState() -> DeviceState {
        var state = DeviceState(status: .connected)
        state.connected = true
        state.name = "MOMENTUM 5"
        // 2026-11-30 と 12-04 に実機で観測した応答をそのまま流し込む
        let frames: [(UInt16, [UInt8])] = [
            (0x0703, [80]), (0x1301, [0, 6, 0, 21, 0, 5]), (0x1306, Array("M5AEBT White\0".utf8)),
            (0x0900, [0x05]), (0x1B01, [1, 0, 3, 1, 2, 0]), (0x1B05, [1]), (0x1B03, [20]),
            (0x0701, [0, 0x03, 0x84]), (0x0702, [0]), (0x0902, [1]), (0x0906, [2]),
            (0x1109, [1]), (0x0501, [1]), (0x090D, [1]), (0x090B, [0]), (0x0915, [1]),
            (0x3705, [1]), (0x3703, [0]), (0x1707, [0]), (0x070B, [1]),
            (0x1100, [0x08, 0xC4, 0x3C, 0, 0]), (0x1082, [50, 30, 0, 0, 0, 0, 0, 0]),
            (0x108B, [0, 0x00, 0x5A, 1, 0x01, 0x45, 2, 0x05, 0xDC, 3, 0x09, 0xC4, 4, 0x11, 0x94, 5, 0x1F, 0x40, 6, 0x32, 0xC8, 7, 0x3E, 0x80]),
        ]
        for (command, payload) in frames {
            Device.handleFrame(Frame(command: command, payload: payload), &state)
        }
        return state
    }

    @MainActor
    static func run(directory: String) -> String {
        var report = ""
        let folder = URL(fileURLWithPath: directory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let presets = PresetStore(user: [Preset(name: "夜用", gains: [-20, -10, 0, 5, 10, 15, 20, 0])], persists: false)

        var cases: [(String, DeviceState, Page)] = Page.allCases.map { ($0.rawValue, sampleState(), $0) }
        cases.append(("not-connected", DeviceState(status: .unreachable), .noise))
        cases.append(("paused", DeviceState(status: .paused), .sound))

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for (name, state, page) in cases {
                let view = ContentView(page: page)
                    .environmentObject(DeviceController(preview: state))
                    .environmentObject(presets)
                    .frame(width: 780, height: 560)
                let suffix = appearance == .aqua ? "light" : "dark"
                let file = folder.appendingPathComponent("\(name)-\(suffix).png")
                report += render(view, appearance: appearance, to: file) ? "ok    \(file.lastPathComponent)\n" : "FAIL  \(file.lastPathComponent)\n"
            }
        }
        return report
    }

    @MainActor
    private static func render(_ view: some View, appearance: NSAppearance.Name, to file: URL) -> Bool {
        let size = NSSize(width: 780, height: 560)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        // 一覧や遅延して作られる部品が出そろうまで、少しランループを回す
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        host.layoutSubtreeIfNeeded()

        guard let target = window.contentView?.superview ?? window.contentView,
              let bitmap = target.bitmapImageRepForCachingDisplay(in: target.bounds) else { return false }
        target.cacheDisplay(in: target.bounds, to: bitmap)
        window.close()
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: file)) != nil
    }
}
