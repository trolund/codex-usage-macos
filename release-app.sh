#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

if [[ $# -ne 2 || "$1" != "Developer ID Application: "* || -z "$2" ]]; then
    echo 'Usage: bash release-app.sh "Developer ID Application: NAME (TEAMID)" NOTARY_KEYCHAIN_PROFILE' >&2
    exit 2
fi
identity="$1"
profile="$2"
bash build-app.sh "$identity"
app="dist/Codex Usage.app"
archive="dist/Codex Usage-notarized.zip"
# Do not leave an old release around if a new notarization attempt fails.
rm -f -- "$archive"
stage="$(mktemp -d "$PWD/dist/.release.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
zip="$stage/Codex Usage.zip"
ditto -c -k --keepParent "$app" "$zip"
xcrun notarytool submit "$zip" --keychain-profile "$profile" --wait
xcrun stapler staple "$app"
xcrun stapler validate "$app"
codesign --verify --strict --verbose "$app"
spctl --assess --type execute --verbose=2 "$app"
rm -f -- "$zip"
ditto -c -k --keepParent "$app" "$zip"
mv "$zip" "$archive"
echo "Notarized release: $archive"
