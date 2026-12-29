#!/bin/bash
# Runs the Rust and Swift tests in parallel. Use --audio for the real-device check instead.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.cargo/bin:$PATH"

if [[ "${1:-}" == "--audio" ]]; then
    report="$PWD/build/self-test.txt"
    : > "$report"
    open -n -W build/AudioAmp.app --args --self-test "$report"
    cat "$report"
    echo
    [[ "$(tail -n 1 "$report")" == PASS ]]
    exit
fi

cargo build --release
(cargo test --release && cargo clippy --release --all-targets -- -D warnings) &
rust=$!

# Command Line Tools ships Swift Testing outside the default search paths.
developer="$(xcode-select -p)/Library/Developer"
flags=()
if [[ -d "$developer/Frameworks/Testing.framework" ]]; then
    flags=(-Xswiftc -F -Xswiftc "$developer/Frameworks"
        -Xlinker -F -Xlinker "$developer/Frameworks"
        -Xlinker -rpath -Xlinker "$developer/Frameworks"
        -Xlinker -rpath -Xlinker "$developer/usr/lib")
fi
status=0
swift test --scratch-path .build/tests ${flags[@]+"${flags[@]}"} || status=1
wait "$rust" || status=1
exit "$status"
