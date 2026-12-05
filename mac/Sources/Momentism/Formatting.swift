import Foundation
import MomentismCore

func statusText(_ status: Status) -> String {
    switch status {
    case .connecting: return loc("Connecting…")
    case .connected: return loc("Connected")
    case .disconnected: return loc("Disconnected. Waiting to reconnect")
    case .notPaired: return loc("No paired MOMENTUM found")
    case .unreachable: return loc("Can't reach the headphones (check power and Bluetooth)")
    case .paused: return loc("Disconnected. The app stays disconnected until you press Connect.")
    case .denied: return loc("Momentism isn't allowed to use Bluetooth. Allow it under Privacy & Security > Bluetooth in System Settings.")
    }
}

/// コーデック番号の表示名。実機で確認できたものだけ名前を付け、それ以外は番号のまま出す。
func codecName(_ id: UInt8) -> String {
    switch id {
    case 0x05: return "aptX HD"
    case 0x0B: return "USB"
    default: return loc("Unknown (%@)", String(format: "0x%02X", id))
    }
}

/// 「USB · 96 kHz」のように、コーデック名とサンプルレートを並べる。
func codecText(_ state: DeviceState) -> String? {
    // 音を流していないときは 0xFF が返る（2026-12-05 に実機で確認）。そのときは出さない
    guard let codec = state.codec, codec != 0xFF else { return nil }
    guard let hz = state.sampleRateHz else { return codecName(codec) }
    let khz = hz % 1000 == 0 ? "\(hz / 1000)" : String(format: "%.1f", Double(hz) / 1000)
    return "\(codecName(codec)) · \(khz) kHz"
}

/// ヘッドホンは秒で返す（実機で 900 = 15 分）。
func autoOffText(_ seconds: UInt16) -> String {
    if seconds == 0 { return loc("Never") }
    if seconds % 60 == 0 { return loc("%d minutes", Int(seconds / 60)) }
    return loc("%d s", Int(seconds))
}

func frequencyLabel(_ hz: UInt16?) -> String {
    guard let hz else { return "" }
    if hz >= 1000, hz % 1000 == 0 { return "\(hz / 1000)k" }
    if hz >= 1000 { return String(format: "%.1fk", Double(hz) / 1000) }
    return "\(hz)"
}

/// dB を、ヘッドホンに送る 0.1 dB 単位の値にする。
func tenths(_ db: Double) -> Int8 {
    Int8(max(-128, min(127, (db * 10).rounded())))
}
