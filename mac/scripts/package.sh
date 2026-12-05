#!/bin/sh
# 配布用の zip を作る（Xcode が要る）:
#   dist/momentism-<版>-macos.zip
#     Momentism.app（Apple シリコンと Intel の両対応）、LICENSE、README.md、README.ja.md
#
# 署名は必ずアドホックにする。開発用の証明書で署名すると、証明書の名前（メールアドレスなど）が
# アプリに入るため。公証はしていないので、使う人は初回に警告を手で解除する（README を参照）。
set -eu
cd "$(dirname "$0")/.."
ROOT="$(cd .. && pwd)"

VERSION="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
STAGE="$ROOT/dist/momentism-$VERSION-macos"
ZIP="$STAGE.zip"
rm -rf "$STAGE" "$ZIP" "$ZIP.sha256"
mkdir -p "$STAGE"

# ふだんのビルドとは別の作業フォルダーを使う。デバッグ用の記号にはソースの場所（作った人の
# フォルダー名）が入るので、MOMENTISM_STRIP で取り除く。
MOMENTISM_BUILD_FLAGS="--arch arm64 --arch x86_64 --scratch-path .build/dist" \
MOMENTISM_STRIP=1 \
MOMENTISM_SIGN_ID=- \
MOMENTISM_APP="$STAGE/Momentism.app" \
    scripts/build-app.sh >/dev/null

BIN="$STAGE/Momentism.app/Contents/MacOS/Momentism"
ARCHS="$(lipo -archs "$BIN")"
case "$ARCHS" in *arm64*) ;; *) echo "arm64 is missing: $ARCHS" >&2; exit 1 ;; esac
case "$ARCHS" in *x86_64*) ;; *) echo "x86_64 is missing: $ARCHS" >&2; exit 1 ;; esac
if ! codesign -dv "$STAGE/Momentism.app" 2>&1 | grep -q "Signature=adhoc"; then
    echo "the app is not signed ad hoc" >&2; exit 1
fi
codesign --verify --deep --strict "$STAGE/Momentism.app"
if grep -rqai "$(id -un)" "$STAGE/Momentism.app"; then
    echo "the app still contains the user name" >&2; exit 1
fi

cp "$ROOT/LICENSE" "$ROOT/README.md" "$ROOT/README.ja.md" "$STAGE/"
# 拡張属性やリソースフォークは入れない（作った Mac の情報を持ち出さない）
(cd "$ROOT/dist" && ditto -c -k --norsrc --noextattr --keepParent "momentism-$VERSION-macos" "$ZIP")
HASH="$(shasum -a 256 "$ZIP" | cut -d" " -f1)"
echo "$HASH  $(basename "$ZIP")" > "$ZIP.sha256"
echo "packed $ZIP"
echo "sha256 $HASH"
echo "archs  $ARCHS"
