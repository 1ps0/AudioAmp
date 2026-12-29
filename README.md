# AudioAmp

Set the volume of any app, or everything, from 0% to past 100%, from the menu bar. No audio driver.

1. `./scripts/build.sh`
2. `open build/AudioAmp.app`
3. Play something, click the sliders icon in the menu bar, and drag. Orange means boosted. Click a percentage to reset it to 100%.

macOS asks for System Audio Recording permission the first time you change something. Audio is processed live and never stored.
For volume keys past 100%, turn on **Settings > Volume keys continue past 100%** and allow Accessibility.

Design, measurements and limits: [specs/audio-amp.md](specs/audio-amp.md). Contributor notes: [AGENTS.md](AGENTS.md).
