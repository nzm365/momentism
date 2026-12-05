// ヘッドホンの GAIA サービスへの RFCOMM 接続（IOBluetooth）。
//
// 決まり:
// - つなぐのは GAIA サービス（UUID a2129ff3-…）だけ。iAP2 など他のチャンネルには触れない
// - 閉じるのは自分で開いた RFCOMM チャンネルだけ。機器との接続そのもの（音声）は切らない
//
// IOBluetooth はメインスレッドのランループで動かす。受信や切断もそこに届く。

import Foundation
import IOBluetooth

/// ヘッドホンとバイト列をやり取りする口。本物は `GaiaChannel`。テストでは偽物に差し替える。
protocol Transport: AnyObject {
    var deviceName: String { get }
    /// 機器を見分ける文字列（Bluetooth アドレス）。機種の確認に落ちた機器を次回は飛ばすのに使う。
    var identifier: String { get }
    var onOpen: ((Bool) -> Void)? { get set }
    var onData: (([UInt8]) -> Void)? { get set }
    var onClosed: (() -> Void)? { get set }
    /// 開き始める。結果は `onOpen` に届く。始められなければ false。
    func open() -> Bool
    func send(_ bytes: [UInt8]) -> Bool
    /// 閉じる。以後は何も通知しない。
    func close()
}

final class GaiaChannel: NSObject, IOBluetoothRFCOMMChannelDelegate, Transport {
    private static let serviceUUID: [UInt8] = [
        0xa2, 0x12, 0x9f, 0xf3, 0x08, 0x1b, 0x4c, 0x45,
        0x8a, 0xfe, 0x46, 0x9d, 0x9c, 0x48, 0x42, 0xec,
    ]

    let deviceName: String
    let identifier: String
    var onOpen: ((Bool) -> Void)?
    var onData: (([UInt8]) -> Void)?
    var onClosed: (() -> Void)?

    private let device: IOBluetoothDevice
    private let channelID: BluetoothRFCOMMChannelID
    private var channel: IOBluetoothRFCOMMChannel?

    private init(device: IOBluetoothDevice, channelID: BluetoothRFCOMMChannelID) {
        self.device = device
        self.channelID = channelID
        deviceName = device.name ?? "MOMENTUM"
        identifier = device.addressString ?? ""
    }

    /// GAIA サービスを持つペアリング済み機器を探す。見つからなければ `nil`。
    /// macOS が覚えているサービス情報だけで探すので、ほかのヘッドホンを起こさない。
    /// `skipping` に入っている機器（機種の確認に落ちたもの）は飛ばす。
    static func find(skipping: Set<String> = []) -> GaiaChannel? {
        let uuid = IOBluetoothSDPUUID(bytes: serviceUUID, length: serviceUUID.count)
        for case let device as IOBluetoothDevice in IOBluetoothDevice.pairedDevices() ?? [] {
            if let address = device.addressString, skipping.contains(address) { continue }
            guard let record = device.getServiceRecord(for: uuid) else { continue }
            var id: BluetoothRFCOMMChannelID = 0
            guard record.getRFCOMMChannelID(&id) == kIOReturnSuccess else { continue }
            return GaiaChannel(device: device, channelID: id)
        }
        return nil
    }

    /// 開き始める。結果は `onOpen` に届く。始められなければ false。
    func open() -> Bool {
        var opened: IOBluetoothRFCOMMChannel?
        let result = device.openRFCOMMChannelAsync(&opened, withChannelID: channelID, delegate: self)
        channel = opened
        return result == kIOReturnSuccess
    }

    func send(_ bytes: [UInt8]) -> Bool {
        guard let channel else { return false }
        var copy = bytes
        return channel.writeSync(&copy, length: UInt16(copy.count)) == kIOReturnSuccess
    }

    /// チャンネルを閉じる。以後は何も通知しない。
    func close() {
        onOpen = nil
        onData = nil
        onClosed = nil
        channel?.setDelegate(nil)
        _ = channel?.close()
        channel = nil
    }

    // MARK: IOBluetoothRFCOMMChannelDelegate

    func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        if error == kIOReturnSuccess { channel = rfcommChannel }
        onOpen?(error == kIOReturnSuccess)
    }

    func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        guard let dataPointer, dataLength > 0 else { return }
        onData?(Array(UnsafeRawBufferPointer(start: dataPointer, count: dataLength)))
    }

    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        onClosed?()
    }
}
