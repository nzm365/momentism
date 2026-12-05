// イコライザーのプリセット。組み込みのものと、自分で保存したものの読み書き。
//
// 保存先は `~/Library/Application Support/momentism/eq-presets.txt`。1 行に 1 件で、
// `名前<TAB>g0,g1,...,g7`（ゲインは 0.1 dB 単位の整数）。テキストエディットで直せる形にしてある。
// Windows 版と同じ書式なので、ファイルをそのまま持ってこられる。

import Foundation

public struct Preset: Equatable, Sendable {
    public var name: String
    /// 低い帯域から順に、0.1 dB 単位。
    public var gains: [Int8]

    public init(name: String, gains: [Int8]) {
        self.name = name
        self.gains = gains
    }
}

public enum Presets {
    public static let bands = 8
    /// 名前の長さの上限（文字数）。
    public static let maxNameCharacters = 24

    /// 最初から入っているプリセット（公式アプリの「マイサウンド」の値とは別物）。単位は 0.1 dB。
    /// バンドは低い方から 90 Hz, 325 Hz, 1.5 kHz, 2.5 kHz, 4.5 kHz, 8 kHz, 13 kHz, 16 kHz。
    /// 名前は画面側で訳す（英語の名前がそのまま訳のキーになる）。
    public static let builtin: [Preset] = [
        Preset(name: "Flat", gains: [0, 0, 0, 0, 0, 0, 0, 0]),
        Preset(name: "Bass boost", gains: [50, 30, 0, 0, 0, 0, 0, 0]),
        Preset(name: "Treble boost", gains: [0, 0, 0, 10, 20, 40, 50, 50]),
        Preset(name: "Vocal", gains: [-20, -10, 20, 30, 30, 10, 0, -10]),
        Preset(name: "V-shape", gains: [50, 30, -10, -20, 0, 20, 40, 50]),
    ]

    /// 「カスタム」と組み込みプリセットの名前。どの表示言語のものも、保存する名前には使えない。
    static let reservedNames: [String] = [
        "Custom", "Flat", "Bass boost", "Treble boost", "Vocal", "V-shape",
        "カスタム", "フラット", "低音強調", "高音強調", "ボーカル", "ドンシャリ",
    ]

    /// 保存する名前として使えないか（大文字小文字は区別しない）。
    public static func isReservedName(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return reservedNames.contains { $0.lowercased() == lowered }
    }

    /// 入力された名前を保存できる形に整える。タブや改行は空白にし、前後の空白を落として長さを切る。
    public static func cleanName(_ raw: String) -> String {
        let flat = String(String.UnicodeScalarView(raw.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : $0 }))
        let trimmed = flat.trimmingCharacters(in: .whitespaces)
        return String(trimmed.prefix(maxNameCharacters)).trimmingCharacters(in: .whitespaces)
    }

    /// 読めない行は飛ばす。同じ名前が複数あれば後の行を採る。
    public static func parse(_ text: String) -> [Preset] {
        var out: [Preset] = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            let name = cleanName(String(line[..<tab]))
            let values = line[line.index(after: tab)...].split(separator: ",", omittingEmptySubsequences: false)
            let gains = values.compactMap { Int8($0.trimmingCharacters(in: .whitespaces)) }
            guard gains.count == values.count, gains.count == bands, !name.isEmpty else { continue }
            if let index = out.firstIndex(where: { $0.name == name }) {
                out[index].gains = gains
            } else {
                out.append(Preset(name: name, gains: gains))
            }
        }
        return out
    }

    public static func serialize(_ presets: [Preset]) -> String {
        presets.map { "\($0.name)\t\($0.gains.map(String.init).joined(separator: ","))\n" }.joined()
    }

    /// このアプリのデータ置き場。
    public static var dataDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("momentism")
    }

    static var defaultFile: URL { dataDirectory.appendingPathComponent("eq-presets.txt") }

    /// ファイルが無い、読めないときは空。
    public static func load(from file: URL? = nil) -> [Preset] {
        (try? String(contentsOf: file ?? defaultFile, encoding: .utf8)).map(parse) ?? []
    }

    /// 書きかけで壊れないよう、別名で書いてから置き換える（`atomically`）。
    public static func save(_ presets: [Preset], to file: URL? = nil) throws {
        let file = file ?? defaultFile
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try serialize(presets).write(to: file, atomically: true, encoding: .utf8)
    }
}
