#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release -Xswiftc -warnings-as-errors
bin="$(swift build -c release --show-bin-path)"
app="dist/Codex Usage.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/CodexUsage" "$app/Contents/MacOS/CodexUsage"
install -m 644 Packaging/Info.plist "$app/Contents/Info.plist"
swiftc Packaging/MakeIcon.swift Sources/CodexUsage/Robot.swift -o .build/MakeIcon
.build/MakeIcon .build/Robot.iconset
iconutil -c icns .build/Robot.iconset -o "$app/Contents/Resources/Robot.icns"
codesign --force --options runtime --entitlements Packaging/App.entitlements --sign "${1:--}" "$app"
codesign --verify --strict --verbose "$app"
echo "Built $app"
