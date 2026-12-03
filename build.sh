#!/bin/bash
# 编译并打包成 build/MacFileExplorer.app（只需要 Command Line Tools，不需要 Xcode）
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/MacFileExplorer"
APP=build/MacFileExplorer.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacFileExplorer"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built $APP"
