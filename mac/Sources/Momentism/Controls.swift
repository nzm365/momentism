import AppKit
import MomentismCore
import SwiftUI

/// オン/オフの設定 1 行。ヘッドホンが応答しない項目（`nil`）は行ごと出さない。
struct FeatureToggle: View {
    @EnvironmentObject private var device: DeviceController
    let feature: Feature
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    var enabled = true

    var body: some View {
        if let value = device.state.toggle(feature) {
            Toggle(isOn: Binding(get: { value }, set: { device.set(.toggle(feature, $0)) })) {
                Text(title)
                if let detail { Text(detail) }
            }
            .disabled(!enabled)
        }
    }
}

/// 動かしている間は手元の値だけを変え、離したときに 1 回だけ送るスライダー。
struct CommitSlider: View {
    /// ヘッドホンが答えた値
    let value: Double
    let range: ClosedRange<Double>
    /// 刻み。`nil` なら目盛りなしで滑らかに動く
    let step: Double?
    /// いま表示している値（動かしている途中の値を含む）
    @Binding var draft: Double
    let commit: (Double) -> Void
    @State private var editing = false

    var body: some View {
        Group {
            if let step {
                Slider(value: $draft, in: range, step: step, onEditingChanged: changed)
            } else {
                Slider(value: $draft, in: range, onEditingChanged: changed)
            }
        }
        .onAppear { draft = value }
        .onChange(of: value) { _, new in
            if !editing { draft = new }
        }
    }

    private func changed(_ editing: Bool) {
        self.editing = editing
        if !editing { commit(draft) }
    }
}

/// 縦のスライダー（イコライザー用）。SwiftUI には縦向きが無いので AppKit の NSSlider を使う。
struct VerticalSlider: NSViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// 指を離した、またはキーで動かしたとき
    let commit: (Double) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound,
                              target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.isVertical = true
        slider.isContinuous = true
        slider.controlSize = .small
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.parent = self
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        if abs(slider.doubleValue - value) > 0.001 { slider.doubleValue = value }
    }

    final class Coordinator: NSObject {
        var parent: VerticalSlider

        init(_ parent: VerticalSlider) {
            self.parent = parent
        }

        @objc func changed(_ sender: NSSlider) {
            parent.value = sender.doubleValue
            let dragging: [NSEvent.EventType] = [.leftMouseDown, .leftMouseDragged]
            if let type = NSApp.currentEvent?.type, dragging.contains(type) { return }
            parent.commit(sender.doubleValue)
        }
    }
}

/// 設定のかたまりの下に添える注記。
struct Footnote: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
