// 自己診断（`--selftest=<出力ファイル>`）。実機につないで、対応している設定を 1 つずつ
// 「読む → 変える → 読み直して確かめる → 元に戻す」の順で調べ、結果を文字列で返す。
// 途中で設定が一時的に切り替わる。通常の常駐とは別に、単独で動かす。
// Windows 版の `selftest` と同じ項目、同じ順、同じ出力の形。
//
// `--probe=<出力ファイル>` は読み取りだけを行う（設定は何も変えない）。

import Foundation
import MomentismCore

/// 要求と応答を 1 対 1 でやり取りする経路。
@MainActor
final class Link {
    let channel: GaiaChannel
    private var parser = Parser()
    private var waiting: (id: Int, command: UInt16, continuation: CheckedContinuation<Frame?, Never>)?
    private var nextID = 0
    private var closed = false
    /// 直前の要求が時間切れになった。遅れて届く応答を、次の要求の応答と取り違えないようにする。
    private var needsDrain = false

    init(channel: GaiaChannel) {
        self.channel = channel
    }

    /// チャンネルを開く。開けなければ false。
    func open() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            var done = false
            let finish = { (ok: Bool) in
                if done { return }
                done = true
                continuation.resume(returning: ok)
            }
            channel.onOpen = { ok in finish(ok) }
            channel.onData = { [weak self] bytes in MainActor.assumeIsolated { self?.received(bytes) } }
            channel.onClosed = { [weak self] in MainActor.assumeIsolated { self?.didClose() } }
            if !channel.open() { finish(false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { finish(false) }
        }
    }

    /// 送って、その応答（正常またはエラー）を待つ。通知や他の応答は読み捨てる。
    func request(_ command: UInt16, _ payload: [UInt8] = []) async -> Frame? {
        guard !closed else { return nil }
        if needsDrain {
            // 遅れた応答が届くのを待って読み捨てる（待っている要求が無い間の受信は捨てられる）
            needsDrain = false
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !closed else { return nil }
        }
        Log.sent(command, payload)
        guard channel.send(Gaia.encode(command, payload)) else { return nil }
        nextID += 1
        let id = nextID
        return await withCheckedContinuation { continuation in
            waiting = (id, command, continuation)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                MainActor.assumeIsolated { self?.timedOut(id: id) }
            }
        }
    }

    /// 1 バイトの値を読む。エラー応答や空の応答は `nil`。
    func readByte(_ get: UInt16, _ payload: [UInt8] = []) async -> UInt8? {
        guard let frame = await request(get, payload), frame.kind == .response else { return nil }
        return frame.payload.first
    }

    private func received(_ bytes: [UInt8]) {
        for frame in parser.push(bytes) {
            Log.received(frame.command, frame.payload)
            if let waiting, frame.base == waiting.command, frame.kind == .response || frame.kind == .error {
                finish(id: waiting.id, with: frame)
            }
        }
    }

    private func timedOut(id: Int) {
        guard let current = waiting, current.id == id else { return }
        needsDrain = true
        finish(id: id, with: nil)
    }

    private func didClose() {
        closed = true
        if let waiting { finish(id: waiting.id, with: nil) }
    }

    private func finish(id: Int, with frame: Frame?) {
        guard let current = waiting, current.id == id else { return }
        waiting = nil
        current.continuation.resume(returning: frame)
    }
}

@MainActor
enum Selftest {
    private static func describe(_ frame: Frame?) -> String {
        guard let frame else { return "no response" }
        return frame.kind == .error ? "error \(hex(frame.payload))" : "ok \(hex(frame.payload))"
    }

    private static func pad(_ label: String) -> String {
        label.padding(toLength: 22, withPad: " ", startingAt: 0)
    }

    private static func show<T>(_ value: T?) -> String {
        value.map { "Some(\($0))" } ?? "None"
    }

    /// つないで、相手が Sennheiser だと確かめる。確かめられるまでは機種名の問い合わせしか送らない。
    /// GAIA サービスを持つ別メーカーの機器は飛ばして、次の候補を試す。
    private static func connect() async -> (link: Link?, model: Frame?, header: String) {
        var skipped: Set<String> = []
        var notes = ""
        while let channel = GaiaChannel.find(skipping: skipped) {
            let link = Link(channel: channel)
            if await link.open() {
                if let model = await link.request(Cmd.getModel), Device.isModelResponse(model) {
                    return (link, model, notes + "device: \(channel.deviceName)\n")
                }
                notes += "skipped a device that did not answer as Sennheiser; nothing else was sent to it\n"
            } else {
                notes += "skipped a device whose channel could not be opened\n"
            }
            channel.close()
            // 見分けられない機器は飛ばせないので、ここでやめる
            guard !channel.identifier.isEmpty else { break }
            skipped.insert(channel.identifier)
        }
        return (nil, nil, notes + (notes.isEmpty ? "FAIL  no paired device with the GAIA service\n" : "FAIL  no Sennheiser device could be reached\n"))
    }

    private static let readOnly: [(String, UInt16)] = [
        ("model", Cmd.getModel),
        ("firmware", Cmd.getFirmware),
        ("battery", Cmd.getBattery),
        ("charging", Cmd.getCharging),
        ("codec", Cmd.getCodec),
        ("sample rate", Cmd.getSampleRate),
        ("eq config", Cmd.getEqConfig),
    ]

    /// 読み取りだけの確認。設定は何も変えない。
    static func probe() async -> String {
        let (link, _, header) = await connect()
        guard let link else { return header }
        defer { link.channel.close() }
        var out = header
        var state = DeviceState()
        var failures = 0
        var gets = Device.queryAll().filter { $0.command != Cmd.registerNotification }
        gets += (0..<8).map { Request(Cmd.getEqBand, [$0]) }
        for request in gets {
            let frame = await link.request(request.command, request.payload)
            if let frame, frame.kind == .response {
                Device.handleFrame(frame, &state)
                out += "ok    read  \(String(format: "%04X", request.command)) \(hex(request.payload))  \(hex(frame.payload))\n"
            } else {
                failures += 1
                out += "FAIL  read  \(String(format: "%04X", request.command)) \(hex(request.payload))  \(describe(frame))\n"
            }
        }
        out += "state: model=\(state.model) firmware=\(state.firmware) battery=\(show(state.battery)) charging=\(show(state.charging)) "
        out += "codec=\(show(state.codec)) sampleRate=\(show(state.sampleRateHz)) transparency=\(show(state.transparency)) "
        out += "autoOff=\(show(state.autoOffSeconds)) prompt=\(show(state.promptMode)) sidetone=\(show(state.sidetone))\n"
        out += "toggles: " + Feature.allCases.map { "\($0)=\(show(state.toggle($0)))" }.joined(separator: " ") + "\n"
        out += "modes: \(state.modes.map { show($0) }.joined(separator: " ")) eqRange=\(show(state.eqRange.map { "\($0.min)...\($0.max)" }))\n"
        out += failures == 0 ? "RESULT: all reads answered\n" : "RESULT: \(failures) read(s) failed\n"
        return out
    }

    static func run() async -> String {
        let (link, model, header) = await connect()
        guard let link else { return header }
        defer { link.channel.close() }
        var out = header
        var failures = 0

        // 読み取りだけの項目。機種名は、つないだときに確かめた応答をそのまま使う
        for (label, get) in readOnly {
            let frame = get == Cmd.getModel ? model : await link.request(get)
            if let frame, frame.kind == .response {
                out += "ok    read  \(pad(label)) \(hex(frame.payload))\n"
            } else {
                failures += 1
                out += "FAIL  read  \(pad(label)) \(describe(frame))\n"
            }
        }
        // 1 バイトの値を持つ設定: (名前, 読み取り, 書き込み, 試す値の候補, 先にオンにしておく設定)
        let checks: [(String, UInt16, UInt16, [UInt8], Feature?)] = [
            ("noise cancellation", 0x1A05, 0x1A04, [0, 1], nil),
            ("transparency", 0x1805, 0x1804, [0, 1], nil),
            ("bass boost", 0x1009, 0x1008, [0, 1], nil),
            ("on-head detection", 0x0401, 0x0400, [0, 1], nil),
            ("smart pause", 0x080D, 0x080C, [0, 1], .onHead),
            ("auto answer", 0x080B, 0x080A, [0, 1], .onHead),
            ("comfort call", 0x0815, 0x0814, [0, 1], nil),
            ("spatial audio", 0x3605, 0x3604, [0, 1], nil),
            ("head tracking", 0x3603, 0x3602, [0, 1], .spatialAudio),
            ("touch lock", 0x1607, 0x1606, [0, 1], nil),
            ("battery protection", 0x060B, 0x060A, [0, 1], nil),
            ("tones and voice", Cmd.getPromptMode, Cmd.setPromptMode, [0, 1, 2], nil),
            ("call transparency", Cmd.getSidetone, Cmd.setSidetone, [0, 3, 5], nil),
        ]
        for (label, get, set, candidates, needs) in checks {
            // 前提になる設定がオフなら、いったんオンにして、終わったら戻す
            var restorePrerequisite: UInt16?
            if let needs, await link.readByte(needs.ids.get) == 0 {
                _ = await link.request(needs.ids.set, [1])
                restorePrerequisite = needs.ids.set
            }
            if let original = await link.readByte(get) {
                let target = candidates.first { $0 != original } ?? original
                let ack = await link.request(set, [target])
                let changed = await link.readByte(get)
                _ = await link.request(set, [original])
                let restored = await link.readByte(get)
                if ack?.kind == .response, changed == target, restored == original {
                    out += "ok    write \(pad(label)) \(original) -> \(target) -> \(original)\n"
                } else {
                    failures += 1
                    out += "FAIL  write \(pad(label)) was \(original), sent \(target): ack \(describe(ack)), read back \(show(changed)), after restore \(show(restored))\n"
                }
            } else {
                failures += 1
                out += "FAIL  read  \(pad(label)) no valid response\n"
            }
            if let restorePrerequisite {
                _ = await link.request(restorePrerequisite, [0])
            }
        }

        // 自動電源オフ: [タイマー 0, 秒:u16]
        func readTimer() async -> UInt16? {
            guard let f = await link.request(Cmd.getAutoOff, [0]), f.kind == .response, f.payload.count >= 3 else { return nil }
            return UInt16(f.payload[1]) << 8 | UInt16(f.payload[2])
        }
        func writeTimer(_ seconds: UInt16) async -> Frame? {
            await link.request(Cmd.setAutoOff, [0, UInt8(seconds >> 8), UInt8(seconds & 0xFF)])
        }
        if let original = await readTimer() {
            let target: UInt16 = original == 1800 ? 3600 : 1800
            let ack = await writeTimer(target)
            let changed = await readTimer()
            _ = await writeTimer(original)
            let restored = await readTimer()
            if changed == target, restored == original {
                out += "ok    write \(pad("auto power off")) \(original)s -> \(target)s -> \(original)s\n"
            } else {
                failures += 1
                out += "FAIL  write \(pad("auto power off")) was \(original)s, sent \(target)s: ack \(describe(ack)), read back \(show(changed)), after restore \(show(restored))\n"
            }
        } else {
            failures += 1
            out += "FAIL  read  \(pad("auto power off")) no valid response\n"
        }

        // ノイズコントロールのモード: 応答は [モード, 状態] の並び。書き込みは [モード, 状態]
        func readMode(_ mode: UInt8) async -> UInt8? {
            guard let f = await link.request(Cmd.getModes), f.kind == .response else { return nil }
            var i = 0
            while i + 1 < f.payload.count {
                if f.payload[i] == mode { return f.payload[i + 1] }
                i += 2
            }
            return nil
        }
        for (label, mode) in [("wind noise reduction", UInt8(1)), ("adaptive", UInt8(3))] {
            guard let original = await readMode(mode) else {
                failures += 1
                out += "FAIL  read  \(pad(label)) mode \(mode) not reported\n"
                continue
            }
            let target: UInt8 = original == 0 ? 1 : 0
            let ack = await link.request(Cmd.setMode, [mode, target])
            let changed = await readMode(mode)
            _ = await link.request(Cmd.setMode, [mode, original])
            let restored = await readMode(mode)
            if changed == target, restored == original {
                out += "ok    write \(pad(label)) \(original) -> \(target) -> \(original)\n"
            } else {
                failures += 1
                out += "FAIL  write \(pad(label)) was \(original), sent \(target): ack \(describe(ack)), read back \(show(changed)), after restore \(show(restored))\n"
            }
        }

        // 外音取り込みの強さ（0〜100）
        if let original = await link.readByte(Cmd.getTransparency) {
            let target: UInt8 = original == 60 ? 40 : 60
            let ack = await link.request(Cmd.setTransparency, [target])
            let changed = await link.readByte(Cmd.getTransparency)
            _ = await link.request(Cmd.setTransparency, [original])
            let restored = await link.readByte(Cmd.getTransparency)
            if changed == target, restored == original {
                out += "ok    write \(pad("transparency level")) \(original) -> \(target) -> \(original)\n"
            } else {
                failures += 1
                out += "FAIL  write \(pad("transparency level")) was \(original), sent \(target): ack \(describe(ack)), read back \(show(changed)), after restore \(show(restored))\n"
            }
        } else {
            failures += 1
            out += "FAIL  read  \(pad("transparency level")) no valid response\n"
        }

        // イコライザー: バンドごとに読み書きする。応答の最後のバイトがゲイン（0.1 dB 単位）
        func readGain(_ band: UInt8) async -> UInt8? {
            guard let f = await link.request(Cmd.getEqBand, [band]), f.kind == .response else { return nil }
            return f.payload.last
        }
        for band in UInt8(0)..<8 {
            let label = "equalizer band \(band)"
            guard let original = await readGain(band) else {
                failures += 1
                out += "FAIL  read  \(pad(label)) no valid response\n"
                continue
            }
            let signed = Int8(bitPattern: original)
            let targetSigned: Int8 = signed >= 20 ? signed - 10 : signed + 10
            let target = UInt8(bitPattern: targetSigned)
            let ack = await link.request(Cmd.setEqBand, [band, target])
            let changed = await readGain(band)
            _ = await link.request(Cmd.setEqBand, [band, original])
            let restored = await readGain(band)
            if changed == target, restored == original {
                out += "ok    write \(pad(label)) \(signed) -> \(targetSigned) -> \(signed)\n"
            } else {
                failures += 1
                out += "FAIL  write \(pad(label)) was \(signed), sent \(targetSigned): ack \(describe(ack)), read back \(show(changed)), after restore \(show(restored))\n"
            }
        }

        out += failures == 0 ? "RESULT: all checks passed\n" : "RESULT: \(failures) check(s) failed\n"
        return out
    }
}
