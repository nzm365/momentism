# ほかのスクリプトから読み込む。コマンドラインツールだけの Mac（Xcode なし）でもビルドとテストが通るようにする。
SWIFT_FLAGS=""
SDK_PATH="$(xcrun --show-sdk-path 2>/dev/null || true)"
CLT=/Library/Developer/CommandLineTools
if ! xcode-select -p 2>/dev/null | grep -q "Xcode"; then
    # テスト用のマクロは、置き場所を教えれば使える
    if [ -d "$CLT/usr/lib/swift/host/plugins/testing" ]; then
        SWIFT_FLAGS="$SWIFT_FLAGS -Xswiftc -plugin-path -Xswiftc $CLT/usr/lib/swift/host/plugins/testing"
    fi
    # macOS 27 の SDK では @State がマクロになり、その部品がコマンドラインツールには入っていない。
    # 入っていなければ、1 つ前の SDK でビルドする
    if ! ls "$CLT"/usr/lib/swift/host/plugins/*SwiftUIMacros* >/dev/null 2>&1 && [ -d "$CLT/SDKs/MacOSX26.sdk" ]; then
        SDK_PATH="$CLT/SDKs/MacOSX26.sdk"
        SWIFT_FLAGS="$SWIFT_FLAGS --sdk $SDK_PATH"
    fi
fi
