# AudioAmp living spec

A menu bar app for this Mac that sets the volume of individual apps, or of everything, from 0% to past 100%.
Update this file in the same commit as any behavior change. Mark claims Verified only with a check that was run.

## Behavior

| Area | Behavior |
|---|---|
| Master | One scale. 0-100% is the system volume; above 100% is boost, with system volume at full. |
| Outputs without volume control (some HDMI displays) | Master covers the whole range in software. |
| Apps | Each app that plays audio gets a slider and mute. Helper processes are grouped under their app. |
| Limit | "Maximum volume" field, 100-400%, default 200%. It caps app gain x master gain together. |
| Volume keys | Opt-in. Unchanged up to 100%, then add boost; volume down removes boost first. Option+Shift gives quarter steps. |
| Turning down elsewhere | Lowering system volume by any other route removes master boost. |
| Memory | App settings are saved per app, master boost per output device. |
| At 100% | An app left at 100%, with master at 100%, is not touched: no tap, latency or processing. |

## Signal path

```
 app A ──tap──▶ x gain A ─┐
 app B ──tap──▶ x gain B ─┼─▶ sum ─▶ limiter ─▶ output device ─▶ system volume
 others ─tap──▶ x master ─┘
         (A and B are also multiplied by master)
```

- Core Audio process taps (macOS 14.4+) mute the original and hand us its audio. There is no driver.
- One private aggregate device carries all taps, so a single limiter sees the whole mix.
- "Others" is tapped only while master gain is in use. Our own process is always excluded, to prevent feedback.
- Taps mute only while being read, so if AudioAmp quits or crashes, normal sound returns.
- Audio stops being processed 3 seconds after the last routed app stops playing.

## Quality

- **Plain gain cannot alias.** Multiplying by a constant creates no new frequencies, so there is no Nyquist issue.
  Gain changes ramp over about 10 ms to avoid clicks.
- **Hard clipping would alias.** It creates harmonics above Nyquist that fold back into the audible range.
  The limiter instead turns the level down smoothly, 2 ms ahead of each peak.
- **Peaks between samples** can exceed the samples themselves, most of all near Nyquist. The limiter measures at
  4x resolution and aims for -1 dBTP.
- The limiter acts only while some gain is above 100%. Otherwise the samples are bit-exact.
- Added processing delay: 2.15 ms at 48 kHz, plus Core Audio buffering for the tap, which is not measured.

Measured by `core/tests/audio_quality.rs` at 48 kHz:

| Check | Result |
|---|---|
| 100%, full-scale tone | bit-exact |
| 200%, below the ceiling | exactly 2x |
| True peak at 400%, 60 Hz to 18 kHz | -0.67 dBTP or lower (target -1) |
| Aliases from limiting a 15 kHz tone | below -150 dB |
| Harmonic distortion while limiting hard | -153 dB at 1 kHz, -48 dB at 50 Hz |
| Cost, 4 boosted apps | about 0.1% of one core, excluding Core Audio |

## Decisions

| Decision | Reason |
|---|---|
| Rust for the audio thread, Swift for everything else | No allocation, locks or language runtime in the callback; native UI and Core Audio setup. |
| Taps, not a virtual audio driver | No admin install, and the selected output device stays selected. |
| Listen unmuted until audio arrives | Without permission macOS delivers silence; muting first would silence the user's apps. |
| Ad-hoc signing by default | No certificate exists on this Mac. Cost: macOS may ask for permissions again after a rebuild. |
| Private `responsibility_get_pid_responsible_for_pid` | Links Safari's audio service to Safari. If it disappears, only grouping degrades. |

## Known limits

- Routed audio is stereo; surround is mixed down.
- An app that sends audio to a non-default device is moved to the default device while routed.
- When a routed app resumes after a pause of over 3 seconds, its first moment may play at the original volume.
- Boosting one app limits only routed audio; the final mix with untouched apps can still exceed full scale.
- At most 31 apps can be routed at once.

## Verification status

Checked 2026-12-29 on macOS 15.7.3, AirPods Pro at 48 kHz, with `./scripts/test.sh --audio`:

- A tone from another process came out at 1x, 2x, 0.5x and 0x of its input level.
- Master gain applied to all other audio. Replacing the live graph took 75 ms.
- First use, from listening to in control: about 350 ms.
- A muted output delivers silence to taps, so the app does not listen or warn while muted.

Not checked yet:

- Volume keys and overlay with real key presses (needs Accessibility permission).
- Dragging sliders in the live menu bar panel; only its rendering was checked.
- Boost quality by ear, and output captured after the device.
- Switching outputs while routed, sleep and wake, HDMI output, Safari grouping, launch at login.
