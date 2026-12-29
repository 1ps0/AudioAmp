#!/bin/bash
# Builds build/AudioAmp.app. Set SIGN_IDENTITY to a code-signing identity to keep permissions across rebuilds.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.cargo/bin:$PATH"

cargo build --release
swift build -c release --product AudioAmp

app=build/AudioAmp.app
mkdir -p "$app/Contents/MacOS"
cp app/Resources/Info.plist "$app/Contents/Info.plist"
cp "$(swift build -c release --show-bin-path)/AudioAmp" "$app/Contents/MacOS/AudioAmp"
codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
echo "Built $app"
