// macOS で GAIA の RFCOMM がつながるかを確かめる実験。
// 機種名を読み、Sennheiser の応答が返ったときだけバッテリーを読む。ほかは何も送らない。
//
//   swiftc -swift-version 5 -O gaia.swift -o gaia && ./gaia

import Foundation
import IOBluetooth

let gaiaUUID: [UInt8] = [
    0xa2, 0x12, 0x9f, 0xf3, 0x08, 0x1b, 0x4c, 0x45,
    0x8a, 0xfe, 0x46, 0x9d, 0x9c, 0x48, 0x42, 0xec,
]
let vendor: UInt16 = 0x0495
let getModel: UInt16 = 0x1206
let getBattery: UInt16 = 0x0603

func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
}

func frame(_ command: UInt16, _ payload: [UInt8] = []) -> [UInt8] {
    [0xFF, 0x03, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF),
     UInt8(vendor >> 8), UInt8(vendor & 0xFF),
     UInt8(command >> 8), UInt8(command & 0xFF)] + payload
}

func fail(_ message: String) -> Never {
    print("失敗: \(message)")
    exit(1)
}

final class Probe: NSObject, IOBluetoothRFCOMMChannelDelegate {
    let device: IOBluetoothDevice
    var channel: IOBluetoothRFCOMMChannel?
    var buffer: [UInt8] = []
    var modelConfirmed = false

    init(device: IOBluetoothDevice) {
        self.device = device
    }

    func start() {
        if !device.isConnected() {
            let opened = device.openConnection()
            print("ベースバンド接続: \(String(format: "0x%08X", opened)) (接続中: \(device.isConnected()))")
        }
        print("SDP のキャッシュ: \(device.services?.count ?? 0) 件")
        if hasGaia(device) {
            print("キャッシュに GAIA サービスがあります。SDP の問い合わせを省きます")
            sdpQueryComplete(device, status: kIOReturnSuccess)
            return
        }
        let status = device.performSDPQuery(self)
        if status != kIOReturnSuccess {
            fail("SDP の問い合わせを始められません (\(String(format: "0x%08X", status)))")
        }
    }

    @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        if status != kIOReturnSuccess {
            fail("SDP の問い合わせに失敗 (\(String(format: "0x%08X", status)))")
        }
        let uuid = IOBluetoothSDPUUID(bytes: gaiaUUID, length: gaiaUUID.count)
        guard let record = device.getServiceRecord(for: uuid) else {
            fail("GAIA サービスが SDP にありません")
        }
        var id: BluetoothRFCOMMChannelID = 0
        if record.getRFCOMMChannelID(&id) != kIOReturnSuccess {
            fail("GAIA サービスに RFCOMM チャンネルがありません")
        }
        print("GAIA の RFCOMM チャンネル: \(id)")

        var opened: IOBluetoothRFCOMMChannel?
        let result = device.openRFCOMMChannelSync(&opened, withChannelID: id, delegate: self)
        guard result == kIOReturnSuccess, let opened else {
            fail("チャンネルを開けません (\(String(format: "0x%08X", result)))")
        }
        channel = opened
        print("チャンネルを開きました (MTU \(opened.getMTU()))")
        send(getModel)
    }

    func send(_ command: UInt16) {
        var bytes = frame(command)
        print("送信: \(hex(bytes))")
        let result = channel!.writeSync(&bytes, length: UInt16(bytes.count))
        if result != kIOReturnSuccess {
            fail("送信に失敗 (\(String(format: "0x%08X", result)))")
        }
    }

    func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!,
                           data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        buffer += UnsafeRawBufferPointer(start: dataPointer, count: dataLength)
        while buffer.count >= 8 {
            guard buffer[0] == 0xFF, buffer[1] == 0x03 else {
                buffer.removeFirst()
                continue
            }
            let length = Int(buffer[2]) << 8 | Int(buffer[3])
            guard buffer.count >= 8 + length else { return }
            let packet = Array(buffer[..<(8 + length)])
            buffer.removeFirst(8 + length)
            handle(packet)
        }
    }

    func handle(_ packet: [UInt8]) {
        print("受信: \(hex(packet))")
        let from = UInt16(packet[4]) << 8 | UInt16(packet[5])
        let command = UInt16(packet[6]) << 8 | UInt16(packet[7])
        let payload = Array(packet[8...])
        guard from == vendor else { return }

        if command == getModel | 0x0100 {
            let name = String(decoding: payload.prefix { $0 != 0 }, as: UTF8.self)
            print("機種名: \(name)")
            modelConfirmed = true
            send(getBattery)
        } else if command == getBattery | 0x0100, modelConfirmed, let level = payload.first {
            print("バッテリー: \(level) %")
            finish(0)
        } else if command & 0x0180 == 0x0180 {
            print("エラー応答です")
            finish(1)
        }
    }

    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        print("チャンネルが閉じました")
        exit(1)
    }

    func finish(_ code: Int32) {
        channel?.setDelegate(nil)
        _ = channel?.close()
        exit(code)
    }
}

let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
let candidates = paired.filter { ($0.name ?? "").uppercased().contains("MOMENTUM") }
func hasGaia(_ device: IOBluetoothDevice) -> Bool {
    device.getServiceRecord(for: IOBluetoothSDPUUID(bytes: gaiaUUID, length: gaiaUUID.count)) != nil
}
for (index, item) in candidates.enumerated() {
    print("候補 \(index): \(item.name ?? "?") 接続中=\(item.isConnected()) "
        + "SDP=\(item.services?.count ?? 0) GAIA=\(hasGaia(item)) "
        + "class=\(String(format: "0x%06X", item.classOfDevice))")
}
guard let device = candidates.first(where: { $0.isConnected() })
    ?? candidates.first(where: hasGaia) ?? candidates.first else {
    fail("ペアリング済みの MOMENTUM が見つかりません（Bluetooth の許可も確認してください）")
}
print("候補: \(candidates.count) 台 / ペアリング済み \(paired.count) 台")
print("機器: \(device.name ?? "?") (接続中: \(device.isConnected()))")

let probe = Probe(device: device)
probe.start()

DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
    print("失敗: 15 秒待っても終わりませんでした")
    exit(2)
}
RunLoop.main.run()
