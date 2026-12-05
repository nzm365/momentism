# Momentism

**M**y **O**wn **M**inimal **E**qualizer, **N**oise & **T**ransparency **I**nterface for **S**ennheiser **M**OMENTUM.

[English](README.md) | 日本語

Sennheiser MOMENTUM 5 Wireless の設定を、Windows と Mac から変える常駐アプリです。
ノイズキャンセリング、外音取り込み、イコライザーなどを、スマホを出さずにパソコンで操作できます。
公式アプリ（Sennheiser Smart Control Plus）にはパソコン版がないので作りました。
以下は Windows 版の説明です。Mac 版は [Mac 版](#mac-版)にまとめています。

> **非公式のソフトウェアです。** Sennheiser および Sonova とは関係がありません。
> 使う前に[免責事項](#免責事項)を読んでください。

![サウンドのページ](docs/screenshot-ja.png)

実機（M5AEBT、ファームウェア 6.21.5）で動かしています。2026-12-04 の自己診断では、読み取り 7 項目と
書き込み 25 項目がすべて通りました。

## できること

- バッテリー、コーデックとサンプルレート、ファームウェア、充電中かどうかの表示
- ノイズキャンセリングと外音取り込み、アダプティブ、風切り音の低減
- ベースブースト、空間オーディオ、ヘッドトラッキング
- イコライザー（8 バンド、±6 dB）と、名前を付けて保存できるプリセット
- オンヘッド検出、スマートポーズ、自動受話、快適な通話、通話中の外音取り込み
- 自動電源オフ、操作音と音声ガイダンス、タッチ操作のロック、バッテリー保護
- 接続と切断（切断中は勝手につなぎ直さない）
- Windows の起動時に開始する設定と、Bluetooth の音声を使わない設定
- 日本語と英語の表示

閉じるボタンを押すとトレイに残ります。終了はトレイのメニューから行います。
ヘッドホンやスマホアプリで変えた設定は、こちらの画面にも反映されます。

## ダウンロード

[Releases](https://github.com/nzm365/momentism/releases/latest) から `momentism-<バージョン>-windows-x64.zip` を取り、
展開して `momentism.exe` を実行します。インストーラーはありません。

- 署名していないので、初回は SmartScreen の警告が出ることがあります（「詳細情報」→「実行」で進めます）
- 設定は `%APPDATA%\momentism` に保存します
- やめるときは、「アプリ」ページの 2 つのスイッチをオフに戻してから、実行ファイルと設定フォルダーを消します

## 前提

- Windows 11（Windows 10 には対応していません）
- ヘッドホンと Windows の **Bluetooth ペアリング**（音は USB のままで構いません）
- ペアリングモードには、電源ボタンを 5 秒長押しして入ります（20 秒押すと初期化されます）

設定のやり取りには Bluetooth Classic を使います（RFCOMM 上の GAIA）。USB と BLE では操作できませんでした。

### Bluetooth の音声を使わない場合

ペアリングすると、Windows はこのヘッドホンを Bluetooth の音声機器としても使おうとします（音楽用の A2DP と通話用の HFP）。
音を USB で聞くなら、「アプリ」ページの **「Bluetooth の音声を使わない」** をオンにします。十数秒かかります
（Windows 側で、Audio Sink・Hands-Free・AVRCP のサービスを無効にします）。

オンにしても、このアプリからの操作はそのまま使えます（設定用の GAIA は別のサービスで、RFCOMM でつながります）。
また、アプリで「切断」を押すと、ヘッドホンと Windows の Bluetooth 接続が完全に切れるようになります。
オフのままだと、切断しても Windows は音声機器としてつないだままにします。

## 使い方

```powershell
.\momentism.exe
```

| 指定 | 動作 |
|---|---|
| `--hidden` | ウィンドウを出さず、トレイだけで起動します |
| `--page=1` | 最初に開くページを選びます（0: ノイズコントロール、1: サウンド、2: 装着と通話、3: 本体、4: アプリ） |
| `--lang=en` / `--lang=ja` | 表示言語を固定します。指定しなければ Windows の表示言語に合わせます |
| `--selftest=結果.txt` | 実機の全項目を「読む → 変える → 読み直す → 戻す」の順で調べ、結果を書いて終了します |
| 環境変数 `MOMENTUM_LOG` | 指定したファイルに、送受信したコマンドを追記します |
| 環境変数 `MOMENTUM_PROBE` | 機能番号 0〜31 の通知をすべて購読します。未知の機能を調べるときに使います |

「Windows の起動時に開始する」をオンにすると、いまの実行ファイルの場所を `--hidden` 付きで登録します。
実行ファイルを移したら、一度オフにしてオンに戻してください。

`--selftest` の間は設定が一時的に切り替わります。常駐中のアプリは先に終了してください。

## ビルド

Visual Studio は要りません。GNU 版の Rust と MinGW-w64 を使います。

```powershell
winget install Rustlang.Rustup
rustup default stable-x86_64-pc-windows-gnu
winget install BrechtSanders.WinLibs.POSIX.UCRT
```

新しいターミナルを開いてから実行します。

```powershell
cargo test
cargo build --release
```

配布用の zip は `scripts\package.ps1` で作ります。`dist\` に、実行ファイルとライセンス類をまとめます。

## 構成

| ファイル | 役割 |
|---|---|
| `src/gaia.rs` | GAIA V3 フレームの組み立てと切り出し |
| `src/device.rs` | 接続、コマンド送信、応答と通知の解釈 |
| `src/main.rs` | 画面との橋渡し、トレイ、二重起動防止 |
| `src/presets.rs` | 保存したイコライザー設定の読み書き |
| `src/system.rs` | 自動起動と、Bluetooth 音声サービスの無効化・復元 |
| `src/icon.rs` | アイコンの描画 |
| `ui/app.slint` | 画面（Slint） |
| `lang/` | 翻訳（gettext の .po 形式） |
| `reference/` | 調査に使った小さなプログラム |
| `scripts/package.ps1` | 配布用 zip の作成 |

## Mac 版

![Mac 版のサウンドのページ](docs/screenshot-mac-ja.png)

`mac/` に、SwiftUI で書いた Mac 版があります。できることは Windows 版と同じで、次の点が違います。

- トレイの代わりにメニューバーに常駐します。ウィンドウを閉じてもメニューバーに残り、終了はメニューバーのメニューから行います
- 「Bluetooth の音声を使わない」はありません。「切断」はこのアプリの通信だけを閉じ、音声の接続には触れません
- 自動起動は「アプリ」ページの「ログイン時に開く」で設定します
- プリセットは `~/Library/Application Support/momentism` に保存します

実機（M5AEBT、ファームウェア 6.21.5）と macOS 27.2 で動かしています。2026-12-05 の自己診断では、読み取り 7 項目と
書き込み 25 項目がすべて通りました。

動作を確かめたのは、macOS 27.2 の Apple シリコンの Mac 1 台だけです。macOS 14〜26 と Intel の Mac は、
ビルドの対象にはしていますが、動かして確かめてはいません。

### 前提

- macOS 14 以降（Apple シリコンと Intel の両方に対応）
- ヘッドホンと Mac の **Bluetooth ペアリング**（音は USB のままで構いません）

### ダウンロード

[Releases](https://github.com/nzm365/momentism/releases/latest) から `momentism-<バージョン>-macos.zip` を取り、
展開して `Momentism.app` を「アプリケーション」フォルダーなどに置きます。

Apple の公証を受けていないので、初回は macOS が開くのを止めます。次の手順で開けます。

1. `Momentism.app` を開きます。「開けません」と出たら「完了」を押します
2. 「システム設定」→「プライバシーとセキュリティ」を開き、下のほうにある「このまま開く」を押します
3. 確認の画面で「このまま開く」を選び、パスワードか Touch ID で認証します

そのあと、macOS が Bluetooth の使用許可を聞きます。許可は版を入れ替えるたびに聞き直されます。

やめるときは、「ログイン時に開く」をオフに戻してから、アプリと `~/Library/Application Support/momentism` を消します。

### ビルド

Xcode か、コマンドラインツール（`xcode-select --install`）が要ります。

```sh
mac/scripts/test.sh
mac/scripts/build-app.sh
open mac/build/Momentism.app
```

配布用の zip は `mac/scripts/package.sh` で作ります（Xcode が要ります）。`dist/` に、アプリとライセンス類をまとめます。
配布用は必ず仮の署名（アドホック）にします。

キーチェーンに「Apple Development」の証明書があれば、ビルドはそれで署名します。無ければ仮の署名になり、
作り直すたびに macOS が Bluetooth の許可を聞き直します。証明書は Xcode の Settings → Accounts → Manage Certificates で作れます。

### 起動時の指定

`open mac/build/Momentism.app --args --page=1` のように、`--args` の後ろに書きます。

| 指定 | 動作 |
|---|---|
| `--hidden` | ウィンドウを出さず、メニューバーだけで起動します |
| `--page=1` | 最初に開くページを選びます（番号は Windows 版と同じ） |
| `--lang=en` / `--lang=ja` | 表示言語を固定します。指定しなければ macOS の言語設定に合わせます |
| `--demo` | 見本の状態で画面を開きます。Bluetooth にはつながず、何も送りません |
| `--probe=結果.txt` | 実機の全項目を読むだけ読み、結果を書いて終了します。設定は変えません |
| `--selftest=結果.txt` | Windows 版と同じ自己診断です。常駐中のアプリは先に終了してください |
| `--log=ファイル` または環境変数 `MOMENTUM_LOG` | 指定したファイルに、送受信したコマンドを追記します |

### 構成

| ファイル | 役割 |
|---|---|
| `mac/Sources/MomentismCore/` | GAIA のフレーム、コマンドと状態の解釈、プリセット（画面と Bluetooth に依存しない部分） |
| `mac/Sources/Momentism/Bluetooth.swift` | IOBluetooth での接続（RFCOMM） |
| `mac/Sources/Momentism/DeviceController.swift` | 接続の流れ、再接続、画面に見せる状態 |
| `mac/Sources/Momentism/*View.swift`、`Pages.swift`、`Controls.swift` | 画面（SwiftUI） |
| `mac/Sources/Momentism/Selftest.swift` | `--probe` と `--selftest` |
| `mac/Resources/` | Info.plist と翻訳（`Localizable.strings`） |
| `mac/Tests/` | テスト |
| `mac/scripts/` | ビルド、テスト、アイコンの描画 |

文言の元は英語で、訳は `mac/Resources/ja.lproj/Localizable.strings` にあります。
アプリのアイコンは `mac/scripts/make-icon.swift` が描き、画面内のアイコンには SF Symbols を使っています。

## 翻訳

文言の元は英語で、`ui/app.slint` の `@tr("…")` に書いてあります。言語を増やす手順は 3 つです。

1. `lang/ja/LC_MESSAGES/momentism.po` を `lang/<言語コード>/LC_MESSAGES/` に写し、`msgstr` を訳します
   （`Segoe UI` の訳には、その言語の UI フォント名を入れます）
2. `src/main.rs` の `pick_language` の表に、フォルダー名と Windows の主言語 ID を足します
3. ビルドし直します

保存したプリセットの名前は訳されません。

## 通信の仕組み

ペアリング済みの機器から GAIA サービス（UUID `a2129ff3-081b-4c45-8afe-469d9c4842ec`）を探し、
RFCOMM で Qualcomm GAIA V3 のフレームをやり取りします。

```text
FF 03 <長さ:u16> 04 95 <コマンド:u16> <ペイロード>
```

コマンド ID の bit7-8 が種別です（要求 / 通知 `|0x0080` / 応答 `|0x0100` / エラー `|0x0180`）。

コマンド表は次の 2 つを参考にしました。使ったのは番号と値の範囲だけで、コードは写していません。

- [Oein/sennheiser-desktop-client の PROTOCOL.md](https://github.com/Oein/sennheiser-desktop-client/blob/main/PROTOCOL.md)（MOMENTUM 4 / ACCENTUM 向けの解析）
- [Ariazonaa/momentum-control](https://github.com/Ariazonaa/momentum-control)（MIT）

MOMENTUM 5 で確かめた内容は、`src/device.rs` の定数とテストにあります。

iAP2 チャンネル（UUID `00000000-deca-fade-deca-deafdecacaff`）には GAIA を送らないでください。
別の機種で電源が落ちた報告があります。

## 分かっていないこと

- ノイズコントロールの中間の値の聞こえ方
- アダプティブがオンのときの、この値の効き方
- コーデック番号（`0x0B` を USB、`0x05` を aptX HD とし、ほかは番号のまま表示します）
- 空間オーディオと同じ機能から届く通知 `0x3681` の意味

公式アプリがつながると、こちらの接続が一度切れることがあります。自動でつなぎ直します。

マイサウンド、優先オーディオモード、サウンドゾーン、マルチポイントの切り替え、名前の変更には対応していません。

## 免責事項

このソフトウェアは個人が趣味で作ったもので、Sennheiser および Sonova とは関係がありません。
両社の承認も支援も受けていません。「Sennheiser」「MOMENTUM」は各社の商標です。

無保証です。使ったことで起きた損害について、作者は責任を負いません。
ヘッドホンの故障や不具合、メーカー保証への影響も含みます。詳しくは [LICENSE](LICENSE) を見てください。

使う前に、次の点を知っておいてください。

- 公開されていない通信手順を、解析した結果にもとづいて使っています
- 動作を確かめたのは 1 台（M5AEBT、ファームウェア 6.21.5）だけです
- ファームウェアの更新で、動かなくなったり誤動作したりすることがあります
- 「Bluetooth の音声を使わない」は Windows の設定を書き換えます（同じスイッチで元に戻せます）
- 不具合の修正や問い合わせへの対応は約束できません

ヘッドホンの調子がおかしくなったら、アプリを終了して公式アプリで設定を確かめてください。

## ライセンス

ソースコードは [MIT ライセンス](LICENSE)です。

Windows 版の画面には [Slint](https://slint.dev) を、デスクトップアプリ向けのロイヤリティフリーライセンスで使っています。
条件である Slint の表示は「アプリ」ページにあります。改造して配る場合は、この表示を残してください。

実行ファイルに含まれるほかのライブラリのライセンスは、zip の `THIRD-PARTY-LICENSES.txt` にまとめています。

## アイコン

画像ファイルは持たず、`src/icon.rs` が数式から描きます。

| 場所 | 絵柄 | 大きさ |
|---|---|---|
| 実行ファイル | 青い角丸の台座に白いヘッドホン | 16〜256 px の 8 種類を 1 つの .ico に同梱 |
| タイトルバー、タスクバー | 同上 | 64 px |
| 通知領域（トレイ） | 台座なしの単色ヘッドホン | 通知領域の実寸 |
| 画面内のナビゲーション | Segoe Fluent Icons | 16 px |

小さいサイズは縮小せず、線を太くして描き直します。
トレイの色は起動時の Windows モードに合わせます。モードを変えたら、アプリを再起動してください。

絵柄は `cargo test -- --ignored dump_previews` で `target/preview-*.ico` に書き出せます。
`--ignored` だけで実行すると、実機の Bluetooth 音声の設定を切り替えるテストも走ります。
