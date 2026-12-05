import AppKit

@main
enum Entry {
    static func main() {
        // `--selftest=<ファイル>`: 画面を出さずに実機の全項目を調べ、結果をファイルに書いて終わる。
        // 常駐しているアプリとは同時につなげないので、先にそちらを終了しておくこと。
        if let path = argument("--selftest=") {
            headless(path) { await Selftest.run() }
        }
        // `--probe=<ファイル>`: 読み取りだけの確認。設定は変えない。
        if let path = argument("--probe=") {
            headless(path) { await Selftest.probe() }
        }
        // `--watch=<ファイル>`: 画面を出さずに、常駐時と同じ流れでつないで 6 秒後の状態を書き出す。設定は変えない。
        if let path = argument("--watch=") {
            headless(path) {
                let device = DeviceController()
                device.start(ignoringPause: true)
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                let result = String(describing: device.state)
                device.shutdown()
                return result + "\n"
            }
        }
        // `--snapshot=<フォルダ>`: 見本の状態で各ページを PNG に描く。Bluetooth にはつながない。
        if let directory = argument("--snapshot=") {
            _ = NSApplication.shared
            headless(directory + "/report.txt") { Snapshot.run(directory: directory) }
        }
        // `--lang=en` / `--lang=ja`: 表示言語を固定する。この起動のあいだだけ効き、設定には残さない。
        if let language = argument("--lang=") {
            var domain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            domain["AppleLanguages"] = [language]
            UserDefaults.standard.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        }
        MomentismApp.main()
    }

    /// 画面を出さずに `work` を走らせ、結果をファイルに書いて終わる。
    private static func headless(_ path: String, _ work: @escaping @MainActor () async -> String) -> Never {
        Task { @MainActor in
            let result = await work()
            try? result.write(toFile: path, atomically: true, encoding: .utf8)
            exit(result.contains("FAIL") ? 1 : 0)
        }
        RunLoop.main.run()
        exit(2)
    }
}
