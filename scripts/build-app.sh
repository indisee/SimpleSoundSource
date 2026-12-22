#!/bin/bash
# Build build/SimpleSoundSource.app with the driver embedded and print its path.
# Signs ad-hoc unless SIGN_IDENTITY names a certificate.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
bundle="$root/build/SimpleSoundSource.app"
driver="$bundle/Contents/Resources/SimpleSoundSource.driver"

"$root/scripts/build-driver.sh"
swift build -c release --package-path "$root/app"
binaries="$(swift build -c release --package-path "$root/app" --show-bin-path)"

rm -rf "$bundle"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp "$root/app/bundle/Info.plist" "$bundle/Contents/Info.plist"
cp "$binaries/SimpleSoundSource" "$bundle/Contents/MacOS/SimpleSoundSource"
cp -R "$root/build/SimpleSoundSource.driver" "$driver"

# The inner bundle first: the app's signature seals it.
codesign --force --sign "${SIGN_IDENTITY:--}" "$driver"
codesign --force --sign "${SIGN_IDENTITY:--}" "$bundle"
echo "$bundle"
