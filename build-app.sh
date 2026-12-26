#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

identity="${1:--}"
if [[ $# -gt 0 ]]; then shift; fi
# Additional SwiftPM arguments are useful for controlled build environments.
swift build -c release -Xswiftc -warnings-as-errors "$@"
bin="$(swift build -c release --show-bin-path "$@")"
app="dist/Codex Usage.app"
if [[ -L dist ]]; then echo "Refusing to build into a symbolic link." >&2; exit 1; fi
mkdir -p dist
stage="$(mktemp -d "$PWD/dist/.build.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
bundle="$stage/Codex Usage.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 755 "$bin/CodexUsage" "$bundle/Contents/MacOS/CodexUsage"
install -m 644 Packaging/Info.plist "$bundle/Contents/Info.plist"
swiftc Packaging/MakeIcon.swift Sources/CodexUsage/Robot.swift -o "$stage/MakeIcon"
"$stage/MakeIcon" "$bundle/Contents/Resources/Robot.icns"
signing=(--force --options runtime --entitlements Packaging/App.entitlements --sign "$identity")
if [[ "$identity" != "-" ]]; then signing+=(--timestamp); fi
codesign "${signing[@]}" "$bundle"
codesign --verify --strict --verbose "$bundle"
# Replace generated output only after the clean staged bundle has passed verification.
rm -rf -- "$app"
mv "$bundle" "$app"
echo "Built $app"
