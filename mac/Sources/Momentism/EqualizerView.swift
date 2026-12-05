import MomentismCore
import SwiftUI

/// イコライザー: プリセットの選択と、8 本の縦スライダー。
struct EqualizerView: View {
    @EnvironmentObject private var device: DeviceController
    @EnvironmentObject private var presets: PresetStore

    /// ヘッドホンが答えたゲイン（0.1 dB 単位）
    let gains: [Int8]
    let range: EqRange
    let frequencies: [UInt16]

    /// 画面に出している値（dB）。動かしている途中の値を含む
    @State private var drafts: [Double] = Array(repeating: 0, count: Presets.bands)
    @State private var selection = 0
    @State private var naming = false
    @State private var draftName = ""
    @State private var saveError: String?
    @State private var confirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Preset")
                Picker("Preset", selection: Binding(get: { selection }, set: apply)) {
                    let names = presets.names
                    ForEach(names.indices, id: \.self) { index in
                        Text(verbatim: names[index]).tag(index)
                        if index == 0 || index == PresetStore.fixedCount - 1, index != names.count - 1 { Divider() }
                    }
                }
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button("Save as…") {
                    // 自分で保存したものを選んでいるときは、その名前を入れておく（上書きしやすいように）
                    draftName = selection >= PresetStore.fixedCount ? presets.names[selection] : ""
                    saveError = nil
                    naming = true
                }
                Button("Delete") { confirmingDelete = true }
                    .disabled(selection < PresetStore.fixedCount)
            }
            if let saveError {
                Text(verbatim: saveError)
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }
            HStack(spacing: 0) {
                ForEach(0..<Presets.bands, id: \.self) { band in
                    VStack(spacing: 6) {
                        Text(verbatim: gainLabel(drafts[band]))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(drafts[band] == 0 ? .tertiary : .primary)
                        VerticalSlider(value: $drafts[band], range: Double(range.min) / 10...Double(range.max) / 10) { db in
                            // 0.5 dB 刻みに丸める
                            let rounded = (db * 2).rounded() / 2
                            drafts[band] = rounded
                            device.set(.eqBand(UInt8(band), tenths(rounded)))
                        }
                        .frame(width: 24, height: 132)
                        Text(verbatim: frequencyLabel(band < frequencies.count ? frequencies[band] : nil))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.vertical, 4)
        .onAppear { sync(gains) }
        .onChange(of: gains) { _, new in sync(new) }
        .onChange(of: presets.user) { _, _ in sync(gains) }
        .alert("Save preset", isPresented: $naming) {
            TextField("Preset name", text: $draftName)
            Button("Save", action: save)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saves the current slider positions. A preset with the same name is overwritten.")
        }
        .confirmationDialog(
            Text(verbatim: loc("Delete “%@”?", selection < presets.names.count ? presets.names[selection] : "")),
            isPresented: $confirmingDelete
        ) {
            Button("Delete", role: .destructive) {
                // 音は変えていないので、残った中に同じ設定が無ければ「カスタム」になる
                if case let .failure(error) = presets.delete(at: selection) {
                    saveError = error.message
                } else {
                    saveError = nil
                    selection = presets.index(matching: gains, preferring: 0)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func sync(_ gains: [Int8]) {
        drafts = gains.map { Double($0) / 10 }
        selection = presets.index(matching: gains, preferring: selection)
    }

    private func apply(_ index: Int) {
        guard let target = presets.gains(at: index) else {
            // 「カスタム」を選んでも変えるものが無いので、表示を今の状態に戻す
            selection = presets.index(matching: gains, preferring: selection)
            return
        }
        selection = index
        device.set(.eq(target))
    }

    private func save() {
        switch presets.save(name: draftName, gains: drafts.map(tenths)) {
        case let .success(index):
            selection = index
            saveError = nil
        case let .failure(error):
            saveError = error.message
        }
    }

    private func gainLabel(_ db: Double) -> String {
        let rounded = (db * 10).rounded() / 10
        if rounded == 0 { return "0" }
        let text = rounded == rounded.rounded() ? String(format: "%.0f", rounded) : String(format: "%.1f", rounded)
        return rounded > 0 ? "+\(text)" : text
    }
}
