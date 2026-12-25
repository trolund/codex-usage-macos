#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--no-launch" ) ]]; then
    echo "Usage: bash install.sh [--no-launch]" >&2
    exit 2
fi

app="$HOME/Applications/Codex Usage.app"
if [[ -e "$app" || -L "$app" ]]; then
    echo "Codex Usage is already installed. Quit it and move the existing copy out of ~/Applications before reinstalling." >&2
    exit 1
fi

if ! xcrun --find swiftc >/dev/null 2>&1; then
    echo "Install Xcode, open it once to finish setup, then run this installer again." >&2
    exit 1
fi

bash build-app.sh
mkdir -p "$HOME/Applications"
ditto "dist/Codex Usage.app" "$app"
codesign --verify --strict "$app"
echo "Installed Codex Usage in ~/Applications."
if [[ ${1:-} != "--no-launch" ]]; then
    open "$app"
    echo "Look for the robot in your Mac’s menu bar."
fi
