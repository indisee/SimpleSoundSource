#!/bin/bash
# Build build/SimpleSoundSource.driver and print its path.
# Signs ad-hoc unless SIGN_IDENTITY names a certificate.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
target=aarch64-apple-darwin
bundle="$root/build/SimpleSoundSource.driver"

export MACOSX_DEPLOYMENT_TARGET=26.0
cargo build --release --target "$target" \
    --manifest-path "$root/driver/Cargo.toml" --target-dir "$root/driver/target"

rm -rf "$bundle"
mkdir -p "$bundle/Contents/MacOS"
cp "$root/driver/bundle/Info.plist" "$bundle/Contents/Info.plist"
cp "$root/driver/target/$target/release/libsss_driver.dylib" \
    "$bundle/Contents/MacOS/SimpleSoundSource"

codesign --force --sign "${SIGN_IDENTITY:--}" "$bundle"
echo "$bundle"
