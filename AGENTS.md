# AudioAmp

macOS menu bar app: per-app and master volume, past 100%. Read [specs/audio-amp.md](specs/audio-amp.md) before changing behavior.

## Commands

| Task | Command |
|---|---|
| Build `build/AudioAmp.app` | `./scripts/build.sh` |
| Rust and Swift tests, in parallel | `./scripts/test.sh` |
| Real-device check (plays a quiet tone, needs audio permission) | `./scripts/test.sh --audio` |
| Render the panel to a PNG | `build/AudioAmp.app/Contents/MacOS/AudioAmp --snapshot "$PWD/build/panel.png"` |

Needs Rust and Xcode Command Line Tools. Full Xcode is not required. Build before running the last two.

## Layout

- `core/`: Rust audio thread: gain, mixing, limiter, C interface. `core/include` is the matching header.
- `app/Sources/VolumeLogic`: pure rules, unit tested.
- `app/Sources/AudioAmp/MixGraph.swift`: taps and aggregate device. `MixRunner.swift`: its lifecycle, off the main thread.
- `app/Sources/AudioAmp/Mixer.swift`: all user-facing state. Views and keys go through it.

## Rules

- Nothing reached from `amp_io_proc` may allocate, lock, log, block or panic.
- Destroy the IOProc before the engine it points to.
- Never build the "others" tap without excluding our own process: it would feed back.
- Never mute an app before audio is proven to arrive.
- Keep the Rust `repr(C)` types and the C header in step.
- Core Audio can block for two minutes behind the permission prompt. Never call graph code from the main thread.
- Launch the app with `open`. Run directly from a shell, macOS attributes permissions to the terminal.
- Stay inside this folder. Installing to `/Applications`, adding certificates and pushing need the user's approval.
- No AI attribution in commits.
