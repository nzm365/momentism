// 接続の流れを、偽のヘッドホンを相手に確かめる。Bluetooth には触れない。
import Foundation
import Testing
@testable import Momentism
@testable import MomentismCore

/// 送られたコマンドを記録するだけの口。
private final class FakeTransport: Transport {
    let deviceName: String
    let identifier: String
    var onOpen: ((Bool) -> Void)?
    var onData: (([UInt8]) -> Void)?
    var onClosed: (() -> Void)?
    var sent: [Request] = []
    var opened = false
    var closed = false
    var failSends = false
    private var parser = Parser()

    init(name: String = "MOMENTUM 5", identifier: String = "00-00-00-00-00-01") {
        deviceName = name
        self.identifier = identifier
    }

    func open() -> Bool {
        opened = true
        return true
    }

    func send(_ bytes: [UInt8]) -> Bool {
        if failSends { return false }
        sent += parser.push(bytes).map { Request($0.command, $0.payload) }
        return true
    }

    func close() {
        closed = true
        onOpen = nil
        onData = nil
        onClosed = nil
    }

    /// ヘッドホンからの応答を届ける。
    func reply(_ command: UInt16, _ payload: [UInt8] = [], vendor: UInt16 = Gaia.vendorSennheiser) {
        let length = UInt16(payload.count)
        onData?([0xFF, 0x03, UInt8(length >> 8), UInt8(length & 0xFF), UInt8(vendor >> 8), UInt8(vendor & 0xFF),
                 UInt8(command >> 8), UInt8(command & 0xFF)] + payload)
    }

    func take() -> [Request] {
        defer { sent = [] }
        return sent
    }
}

private let model = Array("M5AEBT White\0".utf8)

/// つないで、機種の確認まで済ませた状態を作る。
private func connected() -> (DeviceController, FakeTransport) {
    let transport = FakeTransport()
    let device = DeviceController(find: { transport })
    device.start(ignoringPause: true)
    transport.onOpen?(true)
    transport.reply(0x1306, model)
    _ = transport.take()
    return (device, transport)
}

// 「切断したまま」の設定を書き換えるテストがあるので、順番に走らせる
@Suite(.serialized) struct ControllerTests {
    @Test func asksOnlyForTheModelUntilTheDeviceIsVerified() {
        let transport = FakeTransport()
        let device = DeviceController(find: { transport })
        device.start(ignoringPause: true)
        #expect(transport.opened)
        #expect(device.state.status == .connecting)
        #expect(transport.sent.isEmpty, "開く前は何も送らない")

        transport.onOpen?(true)
        #expect(!device.state.connected && device.state.status == .connecting, "機種を確かめるまでは接続済みと見せない")
        #expect(transport.take() == [Request(Cmd.getModel)])

        // 機種が確かめられるまでは、設定の変更を頼まれても送らない
        device.set(.toggle(.anc, false))
        // 別メーカーの応答や、エラー応答では先へ進まない
        transport.reply(0x1306, model, vendor: 0x001D)
        transport.reply(0x1386, [1])
        #expect(transport.sent.isEmpty)

        transport.reply(0x1306, model)
        #expect(transport.take() == Device.queryAll())
        #expect(device.state.model == "M5AEBT White")
        #expect(device.state.connected && device.state.status == .connected && device.state.name == "MOMENTUM 5")
    }

    @Test func aSendThatFailsRightAfterVerificationStillSchedulesAReconnect() {
        let interval = DeviceController.retryInterval
        defer { DeviceController.retryInterval = interval }
        DeviceController.retryInterval = 0.1

        var transports: [FakeTransport] = []
        let device = DeviceController(find: {
            transports.append(FakeTransport())
            return transports.last
        })
        device.start(ignoringPause: true)
        transports[0].onOpen?(true)
        _ = transports[0].take()
        transports[0].failSends = true
        transports[0].reply(0x1306, model)
        #expect(device.state.status == .disconnected && !device.state.connected)
        // 再接続の予約が、定期的な読み直しの予約で上書きされていないこと
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        #expect(transports.count == 2)
    }

    @Test func aRejectedWriteIsReadBack() {
        let (device, transport) = connected()
        transport.reply(0x3703, [0])
        device.set(.toggle(.headTracking, true))
        #expect(device.state.toggle(.headTracking) == true)
        _ = transport.take()
        transport.reply(0x3782, [0x05]) // 書き込みへのエラー応答
        #expect(transport.take() == [Request(0x3603)])
        transport.reply(0x3703, [0])
        #expect(device.state.toggle(.headTracking) == false)

        transport.reply(0x1181, [0x05]) // イコライザーの書き込みが拒否された
        #expect(transport.take() == [Request(Cmd.registerNotification, [8])])
    }

    @Test func aDeviceThatFailsVerificationIsSkippedNextTime() {
        let other = FakeTransport(name: "Other", identifier: "AA")
        let momentum = FakeTransport(name: "MOMENTUM 5", identifier: "BB")
        var asked: [Set<String>] = []
        let device = DeviceController(find: { skipping in
            asked.append(skipping)
            return [other, momentum].first { !skipping.contains($0.identifier) }
        })
        let timeout = DeviceController.verifyTimeout
        defer { DeviceController.verifyTimeout = timeout }
        DeviceController.verifyTimeout = 0.1
        device.start(ignoringPause: true)
        other.onOpen?(true)
        #expect(other.take() == [Request(Cmd.getModel)])
        // 機種の応答が返らないまま待ち時間が過ぎた
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        #expect(other.closed && other.sent.isEmpty)
        #expect(asked == [[], ["AA"]])
        #expect(momentum.opened)
    }

    @Test func aDeviceThatCannotBeOpenedIsSkippedToo() {
        let off = FakeTransport(name: "Other", identifier: "AA")
        let momentum = FakeTransport(name: "MOMENTUM 5", identifier: "BB")
        let device = DeviceController(find: { skipping in
            [off, momentum].first { !skipping.contains($0.identifier) }
        })
        device.start(ignoringPause: true)
        off.onOpen?(false)
        #expect(off.closed && off.sent.isEmpty)
        #expect(momentum.opened, "開けなかった機器の次の候補をすぐ試す")
        momentum.onOpen?(true)
        momentum.reply(0x1306, model)
        #expect(device.state.connected && device.state.name == "MOMENTUM 5")
    }

    @Test func aSlowAnswerFromTheOnlyDeviceIsNotReportedAsNotPaired() {
        let timeout = DeviceController.verifyTimeout
        defer { DeviceController.verifyTimeout = timeout }
        DeviceController.verifyTimeout = 0.1

        let transport = FakeTransport()
        let device = DeviceController(find: { transport })
        device.start(ignoringPause: true)
        transport.onOpen?(true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        #expect(device.state.status == .disconnected, "機器はあったので「見つからない」とは出さない")
    }

    @Test func aDeviceWithoutAnAddressIsRetriedOnlyAfterTheWait() {
        let transport = FakeTransport(name: "Other", identifier: "")
        var asked = 0
        let device = DeviceController(find: { _ in
            asked += 1
            return transport
        })
        device.start(ignoringPause: true)
        transport.onOpen?(false)
        #expect(asked == 1, "見分けられない機器を、待たずに試し直さない")
        #expect(device.state.status == .unreachable)
    }

    @Test func deniedBluetoothIsReportedAsDenied() {
        let device = DeviceController(find: { _ in Issue.record("探しに行った"); return nil }, bluetoothDenied: { true })
        device.start(ignoringPause: true)
        #expect(device.state.status == .denied)
    }

    @Test func reflectsResponsesAndNotifications() {
        let (device, transport) = connected()
        transport.reply(0x0703, [80])
        transport.reply(0x1B05, [1])
        transport.reply(0x3685, [1]) // 通知
        #expect(device.state.battery == 80)
        #expect(device.state.toggle(.anc) == true)
        #expect(device.state.toggle(.spatialAudio) == true)
        #expect(transport.sent.isEmpty)
    }

    @Test func writesASettingAndRereadsItAfterTheAck() {
        let (device, transport) = connected()
        transport.reply(0x1B05, [1])

        device.set(.toggle(.anc, false))
        #expect(transport.take() == [Request(0x1A04, [0])])
        #expect(device.state.toggle(.anc) == false, "画面は先に追従する")

        // 受理の応答が来たら読み直し、その答えで確定する
        transport.reply(0x1B04)
        #expect(transport.take() == [Request(0x1A05)])
        transport.reply(0x1B05, [1])
        #expect(device.state.toggle(.anc) == true, "ヘッドホンの答えが優先")
    }

    @Test func autoOffRereadCarriesTheTimerNumber() {
        let (device, transport) = connected()
        transport.reply(0x0701, [0, 0x03, 0x84])
        device.set(.autoOff(1800))
        #expect(transport.take() == [Request(0x0600, [0, 0x07, 0x08])])
        transport.reply(0x0700)
        #expect(transport.take() == [Request(0x0601, [0])])
        device.set(.autoOff(1234))
        #expect(transport.sent.isEmpty, "一覧にない秒数は送らない")
    }

    @Test func equalizerWaitsForTheRangeAndClamps() {
        let (device, transport) = connected()
        device.set(.eqBand(0, 10))
        #expect(transport.sent.isEmpty, "範囲を読む前は送らない")

        transport.reply(0x1100, [0x08, 0xC4, 0x3C, 0, 0])
        transport.reply(0x1082, [0, 0, 0, 0, 0, 0, 0, 0])
        device.set(.eqBand(1, 127))
        #expect(transport.take() == [Request(0x1001, [1, 60])])
        #expect(device.state.eqGains[1] == 60)

        device.set(.eq([50, 30, 0, 0, 0, 0, 0, 0]))
        #expect(transport.take().count == 8)
        #expect(device.state.eqGains == [50, 30, 0, 0, 0, 0, 0, 0])
    }

    @Test func refreshReadsEverythingAgain() {
        let (device, transport) = connected()
        device.refresh()
        #expect(transport.take() == Device.queryAll())
    }

    @Test func losingTheChannelClearsTheStateAndClosesOnlyTheChannel() {
        let (device, transport) = connected()
        transport.reply(0x0703, [80])
        transport.onClosed?()
        #expect(device.state.status == .disconnected)
        #expect(!device.state.connected && device.state.battery == nil)
        #expect(transport.closed)
        device.set(.toggle(.anc, true))
        #expect(transport.sent.isEmpty, "切れたあとは送らない")
    }

    @Test func aFailedSendCountsAsDisconnected() {
        let (device, transport) = connected()
        transport.failSends = true
        device.set(.toggle(.anc, true))
        #expect(device.state.status == .disconnected)
        #expect(transport.closed)
    }

    @Test func aFailedOpenIsUnreachableAndNoDeviceIsNotPaired() {
        let transport = FakeTransport()
        let device = DeviceController(find: { transport })
        device.start(ignoringPause: true)
        transport.onOpen?(false)
        #expect(device.state.status == .unreachable)
        #expect(transport.sent.isEmpty)

        let none = DeviceController(find: { nil })
        none.start(ignoringPause: true)
        #expect(none.state.status == .notPaired)
    }

    @Test func disconnectStaysDisconnectedUntilConnectIsPressed() {
        let before = DeviceController.staysDisconnected
        defer { DeviceController.staysDisconnected = before }

        var transports: [FakeTransport] = []
        let device = DeviceController(find: {
            transports.append(FakeTransport())
            return transports.last
        })
        device.start(ignoringPause: true)
        transports[0].onOpen?(true)
        transports[0].reply(0x1306, model)

        device.setConnection(false)
        #expect(device.state.status == .paused)
        #expect(transports[0].closed)
        #expect(DeviceController.staysDisconnected)
        device.refresh()
        #expect(transports.count == 1, "切断中は「更新」でもつなぎに行かない")

        // 次に起動したときも、つなぎに行かない
        let next = DeviceController(find: { Issue.record("つなぎに行った"); return nil })
        next.start()
        #expect(next.state.status == .paused)

        device.setConnection(true)
        #expect(transports.count == 2 && transports[1].opened)
        #expect(!DeviceController.staysDisconnected)
    }

    @Test func neverSendsForbiddenCommands() {
        let (device, transport) = connected()
        transport.reply(0x1100, [0x08, 0xC4, 0x3C, 0, 0])
        transport.reply(0x1082, [0, 0, 0, 0, 0, 0, 0, 0])
        for feature in Feature.allCases { device.set(.toggle(feature, true)) }
        device.set(.mode(1, true))
        device.set(.transparency(255))
        device.set(.promptMode(255))
        device.set(.sidetone(255))
        device.set(.eq(Array(repeating: 127, count: 8)))
        device.refresh()
        // 切断、ペアリング削除、初期化、ファームウェア更新（0x0Cxx）は送らない
        let forbidden: Set<UInt16> = [0x1403, 0x1405, 0x1406, 0x0040]
        #expect(transport.sent.allSatisfy { !forbidden.contains($0.command) && $0.command >> 8 != 0x0C })
        #expect(!transport.sent.isEmpty)
    }
}

@Suite struct PresetStoreTests {
    @Test func listsCustomThenBuiltinThenSaved() {
        let store = PresetStore(user: [Preset(name: "自作", gains: [1, 2, 3, 4, 5, 6, 7, 8])], persists: false)
        #expect(store.names.count == PresetStore.fixedCount + 1)
        #expect(store.gains(at: 0) == nil, "先頭はカスタム")
        #expect(store.gains(at: 1) == Array(repeating: 0, count: 8), "フラット")
        #expect(store.gains(at: PresetStore.fixedCount) == [1, 2, 3, 4, 5, 6, 7, 8])
        #expect(store.gains(at: PresetStore.fixedCount + 1) == nil)
        #expect(store.gains(at: -1) == nil)
    }

    @Test func selectionFollowsTheGains() {
        let store = PresetStore(user: [Preset(name: "平ら", gains: Array(repeating: 0, count: 8))], persists: false)
        let flat: [Int8] = Array(repeating: 0, count: 8)
        #expect(store.index(matching: flat, preferring: 0) == 1, "最初に一致したもの")
        #expect(store.index(matching: flat, preferring: PresetStore.fixedCount) == PresetStore.fixedCount, "選択中が一致していればそのまま")
        #expect(store.index(matching: [1, 0, 0, 0, 0, 0, 0, 0], preferring: 1) == 0, "どれとも違えばカスタム")
    }

    @Test func savesOverwritesAndDeletes() {
        let store = PresetStore(user: [], persists: false)
        guard case .failure(.emptyName) = store.save(name: "   ", gains: []) else { Issue.record("空の名前"); return }
        guard case .failure(.reservedName) = store.save(name: "フラット", gains: []) else { Issue.record("予約名"); return }

        let gains: [Int8] = [1, 2, 3, 4, 5, 6, 7, 8]
        guard case let .success(index) = store.save(name: " 夜用 ", gains: gains) else { Issue.record("保存"); return }
        #expect(index == PresetStore.fixedCount && store.user == [Preset(name: "夜用", gains: gains)])

        // 同じ名前は上書き
        _ = store.save(name: "夜用", gains: Array(repeating: 5, count: 8))
        #expect(store.user.count == 1 && store.user[0].gains == Array(repeating: 5, count: 8))

        store.delete(at: 1) // 組み込みは消せない
        #expect(store.user.count == 1)
        store.delete(at: PresetStore.fixedCount)
        #expect(store.user.isEmpty)
    }
}
