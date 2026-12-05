import Foundation

/// 環境変数 `MOMENTUM_LOG` か引数 `--log=<ファイル>` にパスを入れると、送受信を追記する（調査用）。
enum Log {
    private static let start = Date()
    private static let handle: FileHandle? = {
        let path = ProcessInfo.processInfo.environment["MOMENTUM_LOG"] ?? argument("--log=")
        guard let path else { return nil }
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        let handle = FileHandle(forWritingAtPath: path)
        handle?.seekToEndOfFile()
        return handle
    }()

    static func write(_ line: @autoclosure () -> String) {
        guard let handle else { return }
        let elapsed = String(format: "%8.2f", Date().timeIntervalSince(start))
        handle.write(Data("\(elapsed) \(line())\n".utf8))
    }

    static func sent(_ command: UInt16, _ payload: [UInt8]) {
        write(">> \(String(format: "%04X", command)) \(hex(payload))")
    }

    static func received(_ command: UInt16, _ payload: [UInt8]) {
        write("<< \(String(format: "%04X", command)) \(hex(payload))")
    }
}

/// `[4D, 35]` の形（Windows 版の記録と同じ見た目）。
func hex(_ bytes: [UInt8]) -> String {
    "[" + bytes.map { String(format: "%02X", $0) }.joined(separator: ", ") + "]"
}

/// `--name=value` の value。
func argument(_ prefix: String) -> String? {
    CommandLine.arguments.dropFirst().first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
}
