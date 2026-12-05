#!/bin/sh
# Momentism.app を作る。Xcode は要らない（コマンドラインツールだけでよい）。
#   mac/scripts/build-app.sh          → mac/build/Momentism.app
# 署名: キーチェーンに「Apple Development」の証明書があればそれを使う。無ければアドホック。
# アドホックだと、作り直すたびに macOS が Bluetooth の許可を聞き直す。
# 証明書を指定するには MOMENTISM_SIGN_ID に名前かハッシュを入れる（`-` でアドホックを強制）。
# 配るには Apple の開発者登録と、署名・公証が別に要る。
set -eu
cd "$(dirname "$0")/.."
. scripts/toolchain.sh

# scripts/package.sh が使う指定: MOMENTISM_BUILD_FLAGS（swift build に足す引数）、MOMENTISM_APP（出力先）、
# MOMENTISM_STRIP（デバッグ用の記号を取り除く）
SWIFT_FLAGS="$SWIFT_FLAGS ${MOMENTISM_BUILD_FLAGS:-}"
swift build -c release $SWIFT_FLAGS
BIN="$(swift build -c release $SWIFT_FLAGS --show-bin-path)/Momentism"

APP="${MOMENTISM_APP:-build/Momentism.app}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# swift build は「どの SDK で作ったか」を最低対応 OS と同じ版で記録することがある。
# macOS はこの記録を見て見た目の世代を決めるので、実際に使った SDK の版に直す。
# 直さないと、新しい macOS でも古いデザインで描かれる。
SDK_VERSION="$(plutil -extract Version raw "$SDK_PATH/SDKSettings.json")"
vtool -set-build-version macos 14.0 "$SDK_VERSION" -replace -output "$APP/Contents/MacOS/Momentism" "$BIN"
if [ -n "${MOMENTISM_STRIP:-}" ]; then
    strip -S "$APP/Contents/MacOS/Momentism"
fi
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp -R Resources/en.lproj Resources/ja.lproj "$APP/Contents/Resources/"

if [ ! -f build/AppIcon.icns ]; then
    swift scripts/make-icon.swift build/AppIcon.iconset
    iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

SIGN_ID="${MOMENTISM_SIGN_ID:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ { print $2; exit }')}"
if [ -n "$SIGN_ID" ] && [ "$SIGN_ID" != "-" ]; then
    codesign --force --sign "$SIGN_ID" "$APP"
    echo "signed with a development certificate" >&2
else
    codesign --force --sign - "$APP"
    echo "signed ad hoc" >&2
fi
echo "$APP"
