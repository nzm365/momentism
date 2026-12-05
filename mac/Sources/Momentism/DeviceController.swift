// ヘッドホンとの接続の流れ。Windows 版の `run` と `serve` に当たる。
//
// つなぐ → 機種名を尋ねる → Sennheiser の応答が返ったら全項目を読む → 通知と操作を待つ。
// すべてメインスレッドで動く。待ち時間はタイマーで持つので、何も起きていない間は CPU を使わない。

import CoreBluetooth
import Foundation
import MomentismCore

final class DeviceController: ObservableObject {
    /// `--demo` を付けて起動したときは、Bluetooth に触れず、見本の状態で画面だけを動かす。
    static let shared = CommandLine.arguments.contains("--demo") ? DeviceController(preview: Snapshot.sampleState()) : DeviceController()

    @Published private(set) var state = DeviceState()

    private static let pollInterval: TimeInterval = 120
    // 次の 2 つは、テストで短くできるように変数にしてある
    static var retryInterval: TimeInterval = 15
    /// つないだ相手が機種名を答えるまで待つ時間。
    static var verifyTimeout: TimeInterval = 5
    /// チャンネルが開くまで待つ時間。
    private static let openTimeout: TimeInterval = 20
    private static let pausedKey = "stayDisconnected"

    private var channel: Transport?
    /// 機器を探す方法。引数は飛ばす機器。テストでは偽物を返すものに差し替える。
    private var find: (Set<String>) -> Transport? = { GaiaChannel.find(skipping: $0) }
    /// このアプリの Bluetooth 利用を、利用者が OS の設定で断っているか。
    private var bluetoothDenied: () -> Bool = {
        let authorization = CBCentralManager.authorization
        return authorization == .denied || authorization == .restricted
    }
    /// この一巡でつながらなかった機器（開けなかった、または機種の確認に答えなかった）。
    /// GAIA サービスを持つ機器が複数あるとき、同じ 1 台で止まらないように次は飛ばす。
    private var skipped: Set<String> = []
    /// この一巡で最後に起きた失敗。候補が尽きたときに画面へ出す。
    private var roundFailure: Status?
    private var parser = Parser()
    private var verified = false
    private var timer: Timer?
    private var isPreview = false

    init() {}

    /// テスト用。`find` が返す口を相手に、本物と同じ流れで動く。
    init(find: @escaping (Set<String>) -> Transport?, bluetoothDenied: @escaping () -> Bool = { false }) {
        self.find = find
        self.bluetoothDenied = bluetoothDenied
    }

    convenience init(find: @escaping () -> Transport?) {
        self.init(find: { skipping in
            guard let found = find(), !skipping.contains(found.identifier) else { return nil }
            return found
        })
    }

    /// 画面の確認用。Bluetooth には触れず、渡された状態をそのまま出す。
    init(preview: DeviceState) {
        state = preview
        isPreview = true
    }

    /// 「切断したまま」を選んでいるか。次に起動したときにも引き継ぐ。
    static var staysDisconnected: Bool {
        get { UserDefaults.standard.bool(forKey: pausedKey) }
        set { UserDefaults.standard.set(newValue, forKey: pausedKey) }
    }

    func start(ignoringPause: Bool = false) {
        if isPreview { return }
        if Self.staysDisconnected, !ignoringPause {
            pause()
        } else {
            connect()
        }
    }

    // MARK: 画面からの操作

    /// 設定を変える。画面をすぐ追従させるために先に状態へ映し、ヘッドホンの応答で確定する。
    func set(_ setting: Setting) {
        guard verified || isPreview else { return } // 機種が確かめられるまでは何も送らない
        let requests = Device.requests(for: setting, state: state)
        guard !requests.isEmpty else { return }
        var next = state
        switch setting {
        case let .toggle(feature, on):
            next.toggles[feature.rawValue] = on
        case let .mode(mode, on):
            if Int(mode) < next.modes.count { next.modes[Int(mode)] = on ? 1 : 0 }
        case .transparency:
            next.transparency = requests[0].payload[0]
        case let .autoOff(seconds):
            next.autoOffSeconds = seconds
        case .promptMode:
            next.promptMode = requests[0].payload[0]
        case .sidetone:
            next.sidetone = requests[0].payload[0]
        case .eqBand, .eq:
            for request in requests {
                next.eqGains[Int(request.payload[0])] = Int8(bitPattern: request.payload[1])
            }
        }
        if next != state { state = next }
        send(requests)
    }

    /// 最新の状態を読み直す。つながっていなければ、すぐにつなぎ直す。
    func refresh() {
        if isPreview { return }
        if verified {
            send(Device.queryAll())
        } else if channel == nil, state.status != .paused {
            connect()
        }
    }

    func setConnection(_ connect: Bool) {
        if isPreview {
            state = connect ? Snapshot.sampleState() : DeviceState(status: .paused)
            return
        }
        Self.staysDisconnected = !connect
        if connect {
            if state.status == .paused { self.connect() }
        } else {
            pause()
        }
    }

    /// アプリを終えるとき。チャンネルだけを閉じる。
    func shutdown() {
        timer?.invalidate()
        closeChannel()
    }

    // MARK: 接続の流れ

    private func pause() {
        timer?.invalidate()
        closeChannel()
        state = DeviceState(status: .paused)
    }

    private func connect() {
        timer?.invalidate()
        closeChannel()
        state = DeviceState()

        if bluetoothDenied() {
            retryLater(.denied)
            return
        }
        guard let found = find(skipped) else {
            // 候補を一巡した。少し待って、次は最初から探し直す。
            // 機器はあったのにつながらなかったのなら、「見つからない」ではなくその失敗を出す
            let status = roundFailure ?? .notPaired
            skipped = []
            roundFailure = nil
            retryLater(status)
            return
        }
        channel = found
        found.onOpen = { [weak self, weak found] ok in
            guard let self, let found, self.channel === found else { return }
            self.opened(ok)
        }
        found.onData = { [weak self, weak found] bytes in
            guard let self, let found, self.channel === found else { return }
            self.received(bytes)
        }
        found.onClosed = { [weak self, weak found] in
            guard let self, let found, self.channel === found else { return }
            Log.write("channel closed")
            self.retryLater(.disconnected)
        }
        guard found.open() else {
            Log.write("connect failed: could not start opening the channel")
            tryNext(after: .unreachable, skipping: found.identifier)
            return
        }
        schedule(Self.openTimeout) { [weak self] in
            Log.write("connect failed: timed out")
            self?.tryNext(after: .unreachable, skipping: found.identifier)
        }
    }

    /// いまの機器はあきらめて、ほかの候補をすぐ試す。候補が尽きたら `connect` が待ちに入る。
    /// 機器を見分けられない（アドレスが取れない）ときは飛ばせないので、待ってから同じ機器を試す。
    private func tryNext(after failure: Status, skipping identifier: String) {
        guard !identifier.isEmpty else {
            retryLater(failure)
            return
        }
        skipped.insert(identifier)
        roundFailure = failure
        connect()
    }

    private func opened(_ ok: Bool) {
        guard ok, let channel else {
            Log.write("connect failed")
            tryNext(after: .unreachable, skipping: self.channel?.identifier ?? "")
            return
        }
        Log.write("connected to \(channel.deviceName)")
        // 同じ GAIA サービスを持つ別メーカーの機器かもしれないので、まず機種名だけを尋ねる。
        // Sennheiser の応答が返るまで、設定の読み書きは送らず、画面も「接続中」のままにする。
        send([Request(Cmd.getModel)])
        guard self.channel != nil else { return } // 送信に失敗して切れた
        schedule(Self.verifyTimeout) { [weak self] in
            guard let self else { return }
            Log.write("no model response; not a supported device")
            self.tryNext(after: .disconnected, skipping: channel.identifier)
        }
    }

    private func received(_ bytes: [UInt8]) {
        var next = state
        for frame in parser.push(bytes) {
            Log.received(frame.command, frame.payload)
            if !verified {
                guard Device.isModelResponse(frame) else { continue }
                verified = true
                next.connected = true
                next.status = .connected
                next.name = channel?.deviceName ?? ""
                send(Device.queryAll())
                // 送信に失敗して切れたら、再接続の予約をポーリングで上書きしない
                if channel == nil { return }
                // 通知が来ない項目だけ定期的に読み直す
                schedule(Self.pollInterval, repeats: true) { [weak self] in
                    self?.send(Device.polled)
                }
            }
            if let followUp = Device.handleFrame(frame, &next) {
                send([Request(followUp, Device.getPayload(followUp))])
            }
            if channel == nil { return } // 送信に失敗して切れた
        }
        if next != state { state = next }
    }

    /// つながらなかった、または切れた。少し待ってからつなぎ直す。
    private func retryLater(_ status: Status) {
        closeChannel()
        state = DeviceState(status: status)
        schedule(Self.retryInterval) { [weak self] in
            self?.connect()
        }
    }

    private func send(_ requests: [Request]) {
        guard let channel else { return }
        for request in requests {
            Log.sent(request.command, request.payload)
            if !channel.send(Gaia.encode(request.command, request.payload)) {
                Log.write("send failed")
                retryLater(.disconnected)
                return
            }
        }
    }

    private func closeChannel() {
        channel?.close()
        channel = nil
        parser = Parser()
        verified = false
    }

    private func schedule(_ interval: TimeInterval, repeats: Bool = false, _ action: @escaping () -> Void) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: repeats) { _ in action() }
    }
}
