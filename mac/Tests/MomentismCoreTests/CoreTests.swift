// Windows 版（src/gaia.rs、src/device.rs、src/presets.rs）のテストと同じ値で確かめる。
import Foundation
import Testing
@testable import MomentismCore

private func frame(_ command: UInt16, _ payload: [UInt8] = []) -> Frame {
    Frame(command: command, payload: payload)
}

@Suite struct GaiaTests {
    @Test func encodesRequest() {
        #expect(Gaia.encode(0x0603) == [0xFF, 0x03, 0x00, 0x00, 0x04, 0x95, 0x06, 0x03])
        #expect(Gaia.encode(0x1008, [1]) == [0xFF, 0x03, 0x00, 0x01, 0x04, 0x95, 0x10, 0x08, 0x01])
    }

    @Test func parsesSplitAndJoinedFrames() {
        var p = Parser()
        // 実機で観測した応答: バッテリー 100%、続けてベースブーストの応答と通知
        #expect(p.push([0xFF, 0x03, 0x00, 0x01, 0x04]).isEmpty)
        let f = p.push([0x95, 0x07, 0x03, 0x64, 0xFF, 0x03, 0x00, 0x00, 0x04, 0x95, 0x11, 0x08, 0xFF, 0x03, 0x00, 0x01, 0x04, 0x95, 0x10, 0x89, 0x01])
        #expect(f.count == 3)
        #expect(f[0].base == 0x0603 && f[0].kind == .response && f[0].payload == [0x64])
        #expect(f[1].base == 0x1008 && f[1].kind == .response)
        #expect(f[2].base == 0x1009 && f[2].kind == .notification && f[2].payload == [0x01])
    }

    @Test func recoversFromAHeaderWithAnAbsurdLength() {
        var p = Parser()
        let f = p.push([0xFF, 0x03, 0xFF, 0xFF, 0x00, 0x00, 0xFF, 0x03, 0x00, 0x01, 0x04, 0x95, 0x07, 0x03, 0x50])
        #expect(f.count == 1)
        #expect(f[0].base == 0x0603 && f[0].payload == [0x50])
    }

    @Test func skipsGarbageBeforeHeader() {
        var p = Parser()
        let f = p.push([0x00, 0x12, 0xFF, 0x03, 0x00, 0x00, 0x04, 0x95, 0x1B, 0x85])
        #expect(f.count == 1)
        #expect(f[0].base == 0x1A05 && f[0].kind == .error)
    }

    @Test func keepsATrailingFFForTheNextChunk() {
        var p = Parser()
        #expect(p.push([0x00, 0xFF]).isEmpty)
        let f = p.push([0x03, 0x00, 0x01, 0x04, 0x95, 0x07, 0x03, 0x50])
        #expect(f.count == 1 && f[0].payload == [0x50])
    }
}

@Suite struct DeviceTests {
    @Test func appliesObservedResponses() {
        var s = DeviceState()
        // 2026-11-30 に実機（M5AEBT, FW 6.21.5）で観測した応答
        Device.handleFrame(frame(0x0703, [0x64]), &s)
        Device.handleFrame(frame(0x1301, [0, 6, 0, 21, 0, 5]), &s)
        Device.handleFrame(frame(0x1306, Array("M5AEBT White\0".utf8)), &s)
        Device.handleFrame(frame(0x0900, [0x0B]), &s)
        Device.handleFrame(frame(0x1B01, [1, 0, 3, 0, 2, 0]), &s)
        Device.handleFrame(frame(0x1B05, [1]), &s)
        #expect(s.battery == 100)
        #expect(s.firmware == "6.21.5")
        #expect(s.model == "M5AEBT White")
        #expect(s.codec == 0x0B)
        #expect(s.modes == [nil, 0, 0, 0])
        #expect(s.toggle(.anc) == true)

        // 通知として届いたサンプルレート（96 kHz）と、自動電源オフ（900 秒 = 15 分）
        Device.handleFrame(frame(0x089A, [0x00, 0x01, 0x77, 0x00]), &s)
        Device.handleFrame(frame(0x0701, [0x00, 0x03, 0x84]), &s)
        Device.handleFrame(frame(0x1885, [1]), &s)
        #expect(s.sampleRateHz == 96_000)
        #expect(s.autoOffSeconds == 900)
        #expect(s.toggle(.transparency) == true)
    }

    @Test func appliesObservedEqualizerFrames() {
        var s = DeviceState()
        // 8 バンド、-6.0〜+6.0 dB
        Device.handleFrame(frame(0x1100, [0x08, 0xC4, 0x3C, 0x00, 0x00]), &s)
        // 最低域を +1.0 dB にした直後の通知
        Device.handleFrame(frame(0x1082, [0x0A, 0, 0, 0, 0, 0, 0, 0]), &s)
        Device.handleFrame(frame(0x108B, [0, 0x00, 0x5A, 1, 0x01, 0x45, 2, 0x05, 0xDC, 3, 0x09, 0xC4, 4, 0x11, 0x94, 5, 0x1F, 0x40, 6, 0x32, 0xC8, 7, 0x3E, 0x80]), &s)
        #expect(s.eqRange == EqRange(min: -60, max: 60))
        #expect(s.eqGains == [10, 0, 0, 0, 0, 0, 0, 0])
        #expect(s.eqFrequencies == [90, 325, 1500, 2500, 4500, 8000, 13000, 16000])

        // 1 バンドだけの読み取り応答は、全体の値を上書きしない
        Device.handleFrame(frame(0x1102, [0x00]), &s)
        #expect(s.eqGains.count == 8)
    }

    @Test func setAckRequestsRereadAndNotificationUpdates() {
        var s = DeviceState()
        #expect(Device.handleFrame(frame(0x1108), &s) == 0x1009)
        #expect(Device.handleFrame(frame(0x1089, [1]), &s) == nil)
        #expect(s.toggle(.bassBoost) == true)
    }

    @Test func eqWriteClampsToTheDeviceRangeAndRejectsUnknownBands() {
        var s = DeviceState()
        #expect(Device.eqWrite(s, band: 0, gain: 10) == nil, "範囲を読む前は送らない")
        s.eqRange = EqRange(min: -60, max: 60)
        s.eqGains = Array(repeating: 0, count: 8)
        #expect(Device.eqWrite(s, band: 2, gain: 35) == [2, 35])
        #expect(Device.eqWrite(s, band: 0, gain: 127) == [0, 60])
        #expect(Device.eqWrite(s, band: 7, gain: -128) == [7, UInt8(bitPattern: -60)])
        #expect(Device.eqWrite(s, band: 8, gain: 0) == nil, "バンドは 0〜7")
    }

    @Test func onlyASennheiserModelResponseVerifiesTheDevice() {
        #expect(Device.isModelResponse(frame(0x1306, Array("M5AEBT White\0".utf8))))
        #expect(!Device.isModelResponse(frame(0x1386, [1])), "エラー応答")
        #expect(!Device.isModelResponse(frame(0x0703, [100])), "別のコマンドの応答")
        #expect(!Device.isModelResponse(Frame(vendor: 0x001D, command: 0x1306)), "別メーカー")
    }

    @Test func spatialAudioFollowsTheObservedNotification() {
        var s = DeviceState()
        Device.handleFrame(frame(0x3685, [1]), &s)
        #expect(s.toggle(.spatialAudio) == true)
        Device.handleFrame(frame(0x3685, [0]), &s)
        #expect(s.toggle(.spatialAudio) == false)
    }

    @Test func appliesDeviceSettingsObservedOn20261204() {
        var s = DeviceState()
        // 実機から届いた通知: 充電中、操作音のみ、サイドトーン 0、タッチロックなし、ヘッドトラッキングなし
        Device.handleFrame(frame(0x0682, [1]), &s)
        Device.handleFrame(frame(0x0882, [1]), &s)
        Device.handleFrame(frame(0x0886, [0]), &s)
        Device.handleFrame(frame(0x1687, [0]), &s)
        Device.handleFrame(frame(0x3683, [0]), &s)
        #expect(s.charging == true)
        #expect(s.promptMode == 1)
        #expect(s.sidetone == 0)
        #expect(s.toggle(.touchLock) == false)
        #expect(s.toggle(.headTracking) == false)
        // 範囲外の値は「読めていない」扱い
        Device.handleFrame(frame(0x0906, [9]), &s)
        #expect(s.sidetone == nil)
        // 書き込みが受理されたら、それぞれの読み取りを送り直す
        #expect(Device.handleFrame(frame(0x0700), &s) == Cmd.getAutoOff)
        #expect(Device.handleFrame(frame(0x0901), &s) == Cmd.getPromptMode)
        #expect(Device.handleFrame(frame(0x0905), &s) == Cmd.getSidetone)
        #expect(Device.getPayload(Cmd.getAutoOff) == [0])
        #expect(Device.getPayload(Cmd.getSidetone).isEmpty)
        // 拒否されたときも読み直す（先に切り替えた画面を実際の値に戻すため）
        #expect(Device.handleFrame(frame(0x0780), &s) == Cmd.getAutoOff)
        #expect(Device.handleFrame(frame(0x1B80, [0x05]), &s) == Cmd.getModes)
        #expect(Device.handleFrame(frame(0x1B82, [0x05]), &s) == Cmd.getTransparency)
        #expect(Device.handleFrame(frame(0x1181, [0x05]), &s) == Cmd.registerNotification)
        #expect(Device.getPayload(Cmd.registerNotification) == [8])
        // イコライザーの書き込みが受理されたときは、通知で値が届くので読み直さない
        #expect(Device.handleFrame(frame(0x1101), &s) == nil)
    }

    @Test func errorMarksFeatureUnavailable() {
        var s = DeviceState()
        Device.handleFrame(frame(0x0501, [1]), &s)
        #expect(s.toggle(.onHead) == true)
        Device.handleFrame(frame(0x0581, [0x01]), &s)
        #expect(s.toggle(.onHead) == nil)
    }

    @Test func settingsBecomeTheSameBytesAsTheWindowsVersion() {
        var s = DeviceState()
        s.eqRange = EqRange(min: -60, max: 60)
        s.eqGains = Array(repeating: 0, count: 8)
        #expect(Device.requests(for: .toggle(.anc, true), state: s) == [Request(0x1A04, [1])])
        #expect(Device.requests(for: .mode(3, false), state: s) == [Request(0x1A00, [3, 0])])
        #expect(Device.requests(for: .transparency(200), state: s) == [Request(0x1A02, [100])])
        #expect(Device.requests(for: .autoOff(900), state: s) == [Request(0x0600, [0, 0x03, 0x84])])
        #expect(Device.requests(for: .autoOff(901), state: s).isEmpty, "一覧にない秒数は送らない")
        #expect(Device.requests(for: .promptMode(9), state: s) == [Request(0x0801, [2])])
        #expect(Device.requests(for: .sidetone(9), state: s) == [Request(0x0805, [5])])
        #expect(Device.requests(for: .eqBand(1, -100), state: s) == [Request(0x1001, [1, UInt8(bitPattern: -60)])])
        #expect(Device.requests(for: .eq([10, 20]), state: s) == [Request(0x1001, [0, 10]), Request(0x1001, [1, 20])])
    }

    @Test func queryAllStartsWithSubscriptionsAndNeverSendsForbiddenCommands() {
        let all = Device.queryAll()
        #expect(all.prefix(7).map(\.payload) == [[3], [4], [8], [11], [12], [13], [27]])
        #expect(all.last == Request(Cmd.getAutoOff, [0]))
        // 切断、ペアリング削除、初期化は送らない
        let forbidden: Set<UInt16> = [0x1403, 0x1405, 0x1406, 0x0040]
        #expect(all.allSatisfy { !forbidden.contains($0.command) })
    }
}

@Suite struct PresetTests {
    @Test func roundTrips() {
        let presets = [
            Preset(name: "夜用", gains: [-60, -25, 0, 5, 10, 15, 60, 0]),
            Preset(name: "Rock 2", gains: [40, 20, 0, -10, 0, 10, 30, 40]),
        ]
        #expect(Presets.parse(Presets.serialize(presets)) == presets)
    }

    @Test func skipsBrokenLinesAndKeepsTheLaterDuplicate() {
        let text = "A\t1,2,3,4,5,6,7,8\nタブなし\nB\t1,2,3\nC\t1,2,3,4,5,6,7,999\n\t0,0,0,0,0,0,0,0\nA\t0,0,0,0,0,0,0,9\r\n"
        #expect(Presets.parse(text) == [Preset(name: "A", gains: [0, 0, 0, 0, 0, 0, 0, 9])])
    }

    @Test func cleansNames() {
        #expect(Presets.cleanName("  低音\tつよめ\n ") == "低音 つよめ")
        #expect(Presets.cleanName("   ") == "")
        #expect(Presets.cleanName(String(repeating: "あ", count: 40)).count == Presets.maxNameCharacters)
    }

    @Test func presetNamesAreReservedInEveryLanguage() {
        for name in ["Flat", "flat", "フラット", "カスタム", "ドンシャリ", "V-shape"] {
            #expect(Presets.isReservedName(name), "\(name)")
        }
        for name in ["保存", "夜用", "Rock"] {
            #expect(!Presets.isReservedName(name), "\(name)")
        }
    }

    @Test func builtinPresetsFitTheHeadphoneRange() {
        for preset in Presets.builtin {
            #expect(preset.gains.count == Presets.bands)
            #expect(preset.gains.allSatisfy { (-60...60).contains($0) })
        }
    }

    @Test func savesAndLoadsAFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("momentism-test-\(UUID().uuidString)/eq-presets.txt")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let presets = [Preset(name: "夜用", gains: [1, 2, 3, 4, 5, 6, 7, 8])]
        try Presets.save(presets, to: file)
        #expect(Presets.load(from: file) == presets)
    }
}
