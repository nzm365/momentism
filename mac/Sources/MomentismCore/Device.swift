// ヘッドホンのコマンド表と、受信フレームを状態に映す処理。
// Windows 版の `src/device.rs` と同じ番号、同じ値の範囲を使う。ここにない番号は送らない。

/// 読み取りコマンド。応答・通知は種別ビットを落とすとこの ID に一致する。
public enum Cmd {
    public static let getBattery: UInt16 = 0x0603
    public static let getFirmware: UInt16 = 0x1201
    public static let getModel: UInt16 = 0x1206
    public static let getCodec: UInt16 = 0x0800
    public static let getSampleRate: UInt16 = 0x081A
    public static let getModes: UInt16 = 0x1A01
    public static let setMode: UInt16 = 0x1A00
    public static let getTransparency: UInt16 = 0x1A03
    public static let setTransparency: UInt16 = 0x1A02
    public static let getAutoOff: UInt16 = 0x0601
    /// `[0, 秒:u16]`。0 秒は「切らない」。
    public static let setAutoOff: UInt16 = 0x0600
    /// 応答は `[状態]`。1 が充電中。
    public static let getCharging: UInt16 = 0x0602
    /// 操作音と音声ガイダンス: 0 = なし、1 = 操作音のみ、2 = 操作音と音声。
    public static let getPromptMode: UInt16 = 0x0802
    public static let setPromptMode: UInt16 = 0x0801
    /// 通話中に自分の声や周囲の音を聞こえるようにする強さ（サイドトーン）。0〜5。
    public static let getSidetone: UInt16 = 0x0806
    public static let setSidetone: UInt16 = 0x0805
    public static let registerNotification: UInt16 = 0x0007
    public static let getEqConfig: UInt16 = 0x1000
    public static let setEqBand: UInt16 = 0x1001
    /// 応答は 1 バンド分、通知は全バンド分のゲインを運ぶ。
    public static let getEqBand: UInt16 = 0x1002
    public static let getEqFrequencies: UInt16 = 0x100B
}

/// 公式アプリと同じく、切らない / 15 分 / 30 分 / 60 分だけを送る。
public let autoOffChoices: [UInt16] = [0, 900, 1800, 3600]
public let promptModeMax: UInt8 = 2
public let sidetoneMax: UInt8 = 5

/// オン/オフだけの設定。
public enum Feature: Int, CaseIterable, Sendable {
    case anc, transparency, bassBoost, onHead, smartPause, autoAnswer, comfortCall
    case spatialAudio, headTracking, touchLock, batteryProtection

    /// (読み取り ID, 書き込み ID)
    public var ids: (get: UInt16, set: UInt16) {
        switch self {
        case .anc: return (0x1A05, 0x1A04)
        case .transparency: return (0x1805, 0x1804)
        case .bassBoost: return (0x1009, 0x1008)
        case .onHead: return (0x0401, 0x0400)
        case .smartPause: return (0x080D, 0x080C)
        case .autoAnswer: return (0x080B, 0x080A)
        case .comfortCall: return (0x0815, 0x0814)
        // 2026-12-04 に実機で確認: 0x3604 [1] に受理応答が返り、通知 0x3685 [1] が届く
        case .spatialAudio: return (0x3605, 0x3604)
        // 以下 3 つの番号は Ariazonaa/momentum-control（MIT）のコマンド表による
        case .headTracking: return (0x3603, 0x3602)
        case .touchLock: return (0x1607, 0x1606)
        case .batteryProtection: return (0x060B, 0x060A)
        }
    }
}

/// 接続の進み具合。文言は画面側で言語に合わせて付ける。
public enum Status: Equatable, Sendable {
    case connecting
    case connected
    /// つながっていたが切れた。再接続を待っている
    case disconnected
    /// ペアリング済みの機器が見つからない
    case notPaired
    /// 機器はあるが、つながらない
    case unreachable
    /// 利用者が切断した。「接続」と言われるまでつなぎに行かない
    case paused
    /// このアプリが Bluetooth を使うことを、利用者が OS の設定で許可していない
    case denied
}

/// 画面に出す状態。`nil` は「まだ読めていない、またはこの機種が応答しない」。
public struct DeviceState: Equatable, Sendable {
    public var connected = false
    public var status: Status = .connecting
    public var name = ""
    public var model = ""
    public var firmware = ""
    public var battery: UInt8?
    public var codec: UInt8?
    public var sampleRateHz: UInt32?
    public var toggles: [Bool?] = Array(repeating: nil, count: Feature.allCases.count)
    /// ノイズコントロールのモード 1〜3 の状態値（添字 0 は未使用）
    public var modes: [UInt8?] = [nil, nil, nil, nil]
    public var transparency: UInt8?
    public var autoOffSeconds: UInt16?
    public var charging: Bool?
    public var promptMode: UInt8?
    public var sidetone: UInt8?
    /// イコライザーの各バンドのゲイン（0.1 dB 単位）。空なら未取得。
    public var eqGains: [Int8] = []
    /// ゲインの下限と上限（0.1 dB 単位）
    public var eqRange: EqRange?
    /// 各バンドの中心周波数（Hz）
    public var eqFrequencies: [UInt16] = []

    public init(status: Status = .connecting) {
        self.status = status
    }

    public func toggle(_ t: Feature) -> Bool? { toggles[t.rawValue] }
}

public struct EqRange: Equatable, Sendable {
    public var min: Int8
    public var max: Int8
    public init(min: Int8, max: Int8) {
        self.min = min
        self.max = max
    }
}

/// 画面からの設定変更。
public enum Setting: Equatable, Sendable {
    case toggle(Feature, Bool)
    case mode(UInt8, Bool)
    case transparency(UInt8)
    /// 自動電源オフまでの秒数（`autoOffChoices` のどれか）
    case autoOff(UInt16)
    case promptMode(UInt8)
    case sidetone(UInt8)
    /// バンド番号と、0.1 dB 単位のゲイン
    case eqBand(UInt8, Int8)
    /// 全バンドをまとめて設定する（プリセット用）
    case eq([Int8])
}

/// 送るコマンド 1 つ分。
public struct Request: Equatable, Sendable {
    public var command: UInt16
    public var payload: [UInt8]
    public init(_ command: UInt16, _ payload: [UInt8] = []) {
        self.command = command
        self.payload = payload
    }
}

public enum Device {
    /// 変更通知を購読する機能番号: バッテリー 3、音声全般 4、EQ 8、タッチ操作 11、外音取り込み 12、ANC 13、空間オーディオ 27
    public static let notificationFeatures: [UInt8] = [3, 4, 8, 11, 12, 13, 27]

    /// 通知が来ないので定期的に読み直す項目。
    public static let polled: [Request] = [Cmd.getBattery, Cmd.getCharging, Cmd.getCodec, Cmd.getSampleRate].map { Request($0) }

    /// 機種を確かめたあとに送る、通知の購読と全項目の読み取り。
    public static func queryAll() -> [Request] {
        var out = notificationFeatures.map { Request(Cmd.registerNotification, [$0]) }
        out += [Cmd.getModel, Cmd.getFirmware, Cmd.getBattery, Cmd.getCharging, Cmd.getCodec, Cmd.getSampleRate,
                Cmd.getPromptMode, Cmd.getSidetone, Cmd.getModes, Cmd.getTransparency].map { Request($0) }
        out += Feature.allCases.map { Request($0.ids.get) }
        out.append(Request(Cmd.getEqConfig))
        out.append(Request(Cmd.getAutoOff, [0]))
        return out
    }

    /// 読み直しのコマンドに付ける引数。自動電源オフにはタイマー番号 0 を付ける。
    /// イコライザーは通知の購読（機能番号 8）をやり直すと、全バンドの値が通知で届く（2026-12-05 に実機で確認）。
    public static func getPayload(_ get: UInt16) -> [UInt8] {
        switch get {
        case Cmd.getAutoOff: return [0]
        case Cmd.registerNotification: return [8]
        default: return []
        }
    }

    /// 機種名の問い合わせに Sennheiser として正常に答えたフレームかどうか。
    public static func isModelResponse(_ frame: Frame) -> Bool {
        frame.vendor == Gaia.vendorSennheiser && frame.base == Cmd.getModel && frame.kind == .response
    }

    /// イコライザーの書き込み内容 `[バンド, ゲイン]`。ゲインは機器が答えた範囲に丸める。
    /// 範囲やバンド数をまだ読めていない、またはバンド番号が範囲外なら送らない。
    public static func eqWrite(_ state: DeviceState, band: UInt8, gain: Int8) -> [UInt8]? {
        guard let range = state.eqRange, range.min <= range.max, Int(band) < state.eqGains.count else { return nil }
        let clamped = Swift.min(Swift.max(gain, range.min), range.max)
        return [band, UInt8(bitPattern: clamped)]
    }

    /// 設定変更を、送るコマンドの並びにする。値は決められた範囲に丸め、範囲外の選択肢は送らない。
    public static func requests(for setting: Setting, state: DeviceState) -> [Request] {
        switch setting {
        case let .toggle(t, on):
            return [Request(t.ids.set, [on ? 1 : 0])]
        case let .mode(mode, on):
            return [Request(Cmd.setMode, [mode, on ? 1 : 0])]
        case let .transparency(level):
            return [Request(Cmd.setTransparency, [Swift.min(level, 100)])]
        case let .autoOff(seconds):
            guard autoOffChoices.contains(seconds) else { return [] }
            return [Request(Cmd.setAutoOff, [0, UInt8(seconds >> 8), UInt8(seconds & 0xFF)])]
        case let .promptMode(mode):
            return [Request(Cmd.setPromptMode, [Swift.min(mode, promptModeMax)])]
        case let .sidetone(level):
            return [Request(Cmd.setSidetone, [Swift.min(level, sidetoneMax)])]
        case let .eqBand(band, gain):
            return eqWrite(state, band: band, gain: gain).map { [Request(Cmd.setEqBand, $0)] } ?? []
        case let .eq(gains):
            return gains.enumerated().compactMap { index, gain in
                eqWrite(state, band: UInt8(truncatingIfNeeded: index), gain: gain).map { Request(Cmd.setEqBand, $0) }
            }
        }
    }

    /// 受信フレームを状態に反映する。書き込みに応答が返ったときは、確認のために送る読み取り ID を返す。
    /// 拒否（エラー応答）のときも読み直す。画面は先に切り替えてあるので、実際の値に戻すため。
    @discardableResult
    public static func handleFrame(_ frame: Frame, _ state: inout DeviceState) -> UInt16? {
        guard frame.vendor == Gaia.vendorSennheiser else { return nil }
        let base = frame.base
        let p = frame.payload
        let kind = frame.kind
        let ok = kind == .response || kind == .notification
        let answered = kind == .response || kind == .error

        for t in Feature.allCases {
            let ids = t.ids
            if base == ids.get {
                state.toggles[t.rawValue] = ok ? p.first.map { $0 != 0 } : nil
                return nil
            }
            if base == ids.set {
                return answered ? ids.get : nil
            }
        }

        switch base {
        case Cmd.getBattery:
            state.battery = ok ? p.first.flatMap { $0 <= 100 ? $0 : nil } : nil
        case Cmd.getCodec:
            state.codec = ok ? p.first : nil
        case Cmd.getSampleRate:
            if ok, p.count == 4 {
                let hz = UInt32(p[0]) << 24 | UInt32(p[1]) << 16 | UInt32(p[2]) << 8 | UInt32(p[3])
                state.sampleRateHz = hz > 0 ? hz : nil
            } else {
                state.sampleRateHz = nil
            }
        case Cmd.getModel where ok:
            var text = String(decoding: p, as: UTF8.self)
            while text.hasSuffix("\0") { text.removeLast() }
            state.model = text
        case Cmd.getFirmware where ok && p.count >= 6:
            let part = { (i: Int) in UInt16(p[i]) << 8 | UInt16(p[i + 1]) }
            state.firmware = "\(part(0)).\(part(2)).\(part(4))"
        case Cmd.getModes:
            state.modes = [nil, nil, nil, nil]
            if ok {
                var i = 0
                while i + 1 < p.count {
                    if Int(p[i]) < state.modes.count { state.modes[Int(p[i])] = p[i + 1] }
                    i += 2
                }
            }
        case Cmd.setMode where answered:
            return Cmd.getModes
        case Cmd.getTransparency:
            state.transparency = ok ? p.first : nil
        case Cmd.setTransparency where answered:
            return Cmd.getTransparency
        case Cmd.getEqConfig where ok && p.count >= 3:
            state.eqRange = EqRange(min: Int8(bitPattern: p[1]), max: Int8(bitPattern: p[2]))
        case Cmd.getEqBand where kind == .notification:
            state.eqGains = p.map { Int8(bitPattern: $0) }
        case Cmd.setEqBand where kind == .error:
            return Cmd.registerNotification
        case Cmd.getEqFrequencies where ok:
            state.eqFrequencies = stride(from: 0, to: p.count - 2, by: 3).map { UInt16(p[$0 + 1]) << 8 | UInt16(p[$0 + 2]) }
        case Cmd.setAutoOff where answered:
            return Cmd.getAutoOff
        case Cmd.getCharging:
            state.charging = ok ? p.first.map { $0 == 1 } : nil
        case Cmd.getPromptMode:
            state.promptMode = ok ? p.first.flatMap { $0 <= promptModeMax ? $0 : nil } : nil
        case Cmd.setPromptMode where answered:
            return Cmd.getPromptMode
        case Cmd.getSidetone:
            state.sidetone = ok ? p.first.flatMap { $0 <= sidetoneMax ? $0 : nil } : nil
        case Cmd.setSidetone where answered:
            return Cmd.getSidetone
        case Cmd.getAutoOff:
            state.autoOffSeconds = ok && p.count >= 3 ? UInt16(p[1]) << 8 | UInt16(p[2]) : nil
        default:
            break
        }
        return nil
    }
}
