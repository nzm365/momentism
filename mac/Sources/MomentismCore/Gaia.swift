// Qualcomm GAIA V3 のフレーム（RFCOMM 上の形式）。
//
//     FF 03 <長さ:u16 BE> <ベンダー:u16 BE> <コマンド:u16 BE> <ペイロード…>
//
// コマンド ID の bit7-8 が種別を表す: 要求 `id`、応答 `id|0x0100`、通知 `id|0x0080`、エラー `id|0x0180`。
// Windows 版の `src/gaia.rs` と同じ内容。

public enum Kind: Equatable, Sendable {
    case request, notification, response, error
}

public struct Frame: Equatable, Sendable {
    public var vendor: UInt16
    public var command: UInt16
    public var payload: [UInt8]

    public init(vendor: UInt16 = Gaia.vendorSennheiser, command: UInt16, payload: [UInt8] = []) {
        self.vendor = vendor
        self.command = command
        self.payload = payload
    }

    public var kind: Kind {
        switch command & 0x0180 {
        case 0x0000: return .request
        case 0x0080: return .notification
        case 0x0100: return .response
        default: return .error
        }
    }

    /// 種別ビットを落とした ID。応答・通知・エラーのどれでも元の要求 ID と一致する。
    public var base: UInt16 { command & ~0x0180 }
}

public enum Gaia {
    public static let vendorSennheiser: UInt16 = 0x0495

    /// 受け付けるペイロードの上限。実機の応答は長くても数十バイトなので、これを超える長さは壊れたデータとみなす。
    static let maxPayload = 1024

    public static func encode(_ command: UInt16, _ payload: [UInt8] = []) -> [UInt8] {
        let length = UInt16(payload.count)
        return [0xFF, 0x03, UInt8(length >> 8), UInt8(length & 0xFF),
                UInt8(vendorSennheiser >> 8), UInt8(vendorSennheiser & 0xFF),
                UInt8(command >> 8), UInt8(command & 0xFF)] + payload
    }
}

/// 受信バイト列をためてフレーム単位に切り出す。
public struct Parser: Sendable {
    private var buffer: [UInt8] = []

    public init() {}

    public mutating func push(_ data: [UInt8]) -> [Frame] {
        buffer += data
        var frames: [Frame] = []
        while true {
            // 先頭を FF 03 にそろえる
            if let start = headerIndex() {
                buffer.removeFirst(start)
            } else {
                let keep = buffer.last == 0xFF ? 1 : 0
                buffer.removeFirst(buffer.count - keep)
                break
            }
            if buffer.count < 8 { break }
            let length = Int(buffer[2]) << 8 | Int(buffer[3])
            if length > Gaia.maxPayload {
                // 長さがありえない。たまたま FF 03 に見えただけなので、この 2 バイトを捨てて探し直す
                buffer.removeFirst(2)
                continue
            }
            if buffer.count < 8 + length { break }
            frames.append(Frame(
                vendor: UInt16(buffer[4]) << 8 | UInt16(buffer[5]),
                command: UInt16(buffer[6]) << 8 | UInt16(buffer[7]),
                payload: Array(buffer[8..<(8 + length)])
            ))
            buffer.removeFirst(8 + length)
        }
        return frames
    }

    private func headerIndex() -> Int? {
        guard buffer.count >= 2 else { return nil }
        return (0..<(buffer.count - 1)).first { buffer[$0] == 0xFF && buffer[$0 + 1] == 0x03 }
    }
}
