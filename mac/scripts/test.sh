#!/bin/sh
# 通信部分のテストを走らせる。
set -eu
cd "$(dirname "$0")/.."
. scripts/toolchain.sh
swift test $SWIFT_FLAGS "$@"
