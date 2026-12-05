import Foundation
import MomentismCore

/// イコライザーのプリセット一覧。先頭は「カスタム」（どれにも一致しない状態）、
/// 続いて組み込み、その後ろが自分で保存したもの。
final class PresetStore: ObservableObject {
    /// `--demo` のときは、保存したプリセットを読まず、ファイルにも書かない。
    static let shared = CommandLine.arguments.contains("--demo") ? PresetStore(user: [], persists: false) : PresetStore(user: Presets.load())

    @Published private(set) var user: [Preset]
    private let persists: Bool

    /// 先頭から、削除できない項目の数（カスタム + 組み込み）。
    static let fixedCount = 1 + Presets.builtin.count

    init(user: [Preset], persists: Bool = true) {
        self.user = user
        self.persists = persists
    }

    var names: [String] {
        [loc("preset.Custom")] + Presets.builtin.map { loc("preset." + $0.name) } + user.map(\.name)
    }

    /// 一覧の `index` 番目のゲイン。「カスタム」や範囲外は `nil`。
    func gains(at index: Int) -> [Int8]? {
        guard index >= 1 else { return nil }
        if index <= Presets.builtin.count { return Presets.builtin[index - 1].gains }
        let i = index - Self.fixedCount
        return i < user.count ? user[i].gains : nil
    }

    /// 選択表示を今のゲインに合わせる。選択中のものが一致していればそのまま、
    /// そうでなければ最初に一致したもの、どれとも違えば「カスタム」（0）。
    func index(matching gains: [Int8], preferring current: Int) -> Int {
        if self.gains(at: current) == gains { return current }
        return (1..<(Self.fixedCount + user.count)).first { self.gains(at: $0) == gains } ?? 0
    }

    enum SaveError: Error {
        case emptyName
        case reservedName
        case failed(String)

        var message: String {
            switch self {
            case .emptyName: return loc("Enter a name.")
            case .reservedName: return loc("That name is already used by a built-in preset.")
            case let .failed(reason): return loc("Couldn't save: %@", reason)
            }
        }
    }

    /// 保存して、一覧での位置を返す。同じ名前があれば上書きする。
    func save(name raw: String, gains: [Int8]) -> Result<Int, SaveError> {
        let name = Presets.cleanName(raw)
        if name.isEmpty { return .failure(.emptyName) }
        if Presets.isReservedName(name) { return .failure(.reservedName) }
        var next = user
        if let i = next.firstIndex(where: { $0.name == name }) {
            next[i].gains = gains
        } else {
            next.append(Preset(name: name, gains: gains))
        }
        // 書けなかったら一覧も変えない（画面とファイルを食い違わせない）
        do {
            if persists { try Presets.save(next) }
        } catch {
            return .failure(.failed(error.localizedDescription))
        }
        user = next
        return .success(Self.fixedCount + (next.firstIndex { $0.name == name } ?? 0))
    }

    /// 消す。書けなかったら一覧も変えず、理由を返す。組み込みや範囲外は何もしない。
    @discardableResult
    func delete(at index: Int) -> Result<Void, SaveError> {
        let i = index - Self.fixedCount
        guard user.indices.contains(i) else { return .success(()) }
        var next = user
        next.remove(at: i)
        do {
            if persists { try Presets.save(next) }
        } catch {
            return .failure(.failed(error.localizedDescription))
        }
        user = next
        return .success(())
    }
}
