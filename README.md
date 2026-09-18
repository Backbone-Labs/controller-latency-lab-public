# Controller Timing Lab

Controller timing research source for external technical review. This repository contains the iOS capture app, Python analyzer, synthetic tests, and measurement protocol. It contains no recorded sessions or published hardware benchmark dataset. See [REVIEW_NOTES.md](REVIEW_NOTES.md) for timestamp assumptions and questions for reviewers.

A native iOS research harness for comparing controller event delivery with an acoustic button-click reference, using an iPhone and the controllers you already own. Includes an Xcode project, raw-data export, a dependency-free Python analyzer, and a paired measurement protocol.

**Status:** app 1.1 adds guided, silent press–hold–release trials and retains complete trial/cue records alongside raw audio and input events. Analyzer 2.0 adds two-threshold onset detection, release diagnostics and full-cycle waveform review. Software tests and Release builds are checked locally. These are research tools: hardware timing remains uncalibrated; synthetic checks are not controller benchmarks.

## What you can measure

The primary result is:

```
acoustic proxy (ms) = 1,000 × (controller callback host time − microphone transient sample host time)
paired difference = Bluetooth run median − wired run median
```

Positive paired differences mean the Bluetooth callback occurred later relative to the acoustic reference in these runs. Negative acoustic values are valid and retained: a button can electrically actuate before its loudest mechanical click.

This avoids waiting for a screen refresh or playing a response sound. It **does not establish absolute electrical button-to-app latency**. The mechanical click is an imperfect reference for switch closure; microphone timing also has uncalibrated systematic uncertainty. See [the measurement protocol](PROTOCOL.md) before citing results.

The most useful within-unit experiment uses the **same physical Backbone Pro, same button, same phone and microphone position**, compared wired and over Bluetooth. Repeat this within each DualSense/Xbox unit where your actual model and phone support both connections. Cross-controller acoustic values cannot establish an electrical latency ranking because switch mechanics differ.

**Controller setup:** Record the exact physical controller, firmware, declared transport, and observed Game Mode state for each run. Presets are labels, not evidence of firmware capabilities or a negotiated Bluetooth interval. The Game Mode presets require an explicit observation before recording; selecting one does not change the OS setting. See the [study matrix](PROTOCOL.md#controller-matrix).

The app also records framework event-change timestamps. Their intervals are diagnostics, **not** Bluetooth packet intervals or a measurement of transport latency. Negotiated 7.5 ms / 15 ms timing is not observable through this harness.

## Install on an iPhone

Follow [the development setup](DEVELOPMENT.md) to build locally. The GitHub Actions workflow runs software checks and compiles the app with an iOS Simulator SDK.

Requires a Mac with full Xcode and an iOS SDK that supports the connected phone. The deployment target is iOS 17. Use a current SDK for newer phones and Game Mode behavior. No third-party app libraries are required.

1. Open `ControllerTimingLab.xcodeproj` in Xcode. Select the **ControllerTimingLab** scheme.
2. Configure your development team and a unique bundle identifier using the ignored `Config/Signing.local.xcconfig` file described in [DEVELOPMENT.md](DEVELOPMENT.md#laptop-signing). Sign into the corresponding Apple account in Xcode. Signing is deliberately unconfigured in shared source.
3. Connect and trust the iPhone; enable Developer Mode if prompted. Select it as the run destination and build/install. Complete a device pilot before collecting reportable measurements; the successful Simulator build does not validate hardware behavior.
4. After installation, stop the Xcode session and open **Timing Lab** from the phone’s Home Screen. Measure a Release build with no debugger attached. Disconnect the Mac during controller tests.
5. Pair or attach exactly one controller. Confirm that pressing the selected button increments the counter. First test export and analysis with a short pilot before collecting the full experiment.

If an engineer is building this for you, they can use the project with their existing development signing/distribution workflow. The source checkout is not an installable IPA or TestFlight link.

Optional build check on a Mac with Xcode:

```sh
xcodebuild -project ControllerTimingLab.xcodeproj \
  -scheme ControllerTimingLab -configuration Release \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

A simulator build checks compilation; it cannot validate phone/controller timing.

## Run a first measurement

1. Use a quiet room and the built-in microphone. Keep the phone/controller position fixed. Avoid talking, rubbing the phone, audio accessories, and controller headphone connections during capture.
2. Load a controller preset, then fill in the physical unit ID (`Pro-1` or `DualSense-1`), firmware, paired block ID (`1`), declared transport, and observed Game Mode state. Presets preserve unit/firmware within a controller family, reset them when switching families, and reset Game Mode observation to Unknown. Check these fields every run.
3. Choose one digital button and enable **Record acoustic reference**. Confirm the detected controller, labels, transport and observed Game Mode with the setup checkbox. Changing setup invalidates that confirmation. The labels follow GameController’s layout: **A means the bottom face button**, including Cross on a conventional DualSense layout.
4. Release the button, start, grant microphone access, and keep quiet during preparation. Follow the full-screen **Rest → Press and hold → Keep holding → Release** cues. Hold until Release appears (at least 700 ms after the press is delivered to the trial UI). The app waits for the actual release and a 300 ms audio tail, then varies the next rest by 600–1200 ms. It counts fixed attempts, including invalid ones; it never silently retries to reach a preferred number of acoustic matches. Stop preserves incomplete attempts. An eight-second press timeout consumes an attempt; a release timeout is flagged while the app waits for release, bounded by a five-minute run limit.
5. Share the saved run ZIP to your Mac. Change transport and repeat with the **same paired block ID**. Keep condition labels exact and physical unit IDs stable.
6. Review the first pair before collecting more. If the button click is too quiet or ambiguous, this hardware-free technique may not resolve the difference for that setup.

Microphone capture can be disabled for event diagnostics. Those runs cannot produce an acoustic latency estimate. The app produces no beep, haptic response or controller LED command. Silent visual cues organize the trial and are not the measurement origin. “Passed sequencing” is not an acoustic-quality verdict; sound review happens after export.

## Analyze exports

Requires Python 3.9 or later, standard library only. Keep phone exports in a dedicated directory:

```sh
python3 analysis/analyze.py exports/*.zip --out results/pilot
```

For the complete paired experiment:

```sh
python3 analysis/analyze.py exports/*.zip --out results/pro-wired-v-bt \
  --compare 'Pro wired' 'Pro Bluetooth'
```

For the DualSense candidate fast condition, export that controller’s runs to a separate directory:

```sh
python3 analysis/analyze.py dualsense-exports/*.zip --out results/dualsense-fast \
  --compare 'DualSense wired' 'DualSense Bluetooth GM on'
```

Keep Game Mode observed On in both runs of that comparison where supported. Separately compare `DualSense Bluetooth GM off` against `DualSense Bluetooth GM on` using matched blocks to test the whole Game Mode effect. Confirm your actual DualSense and iPhone accept wired input before collecting the matrix; a charging connection alone is insufficient.

Outputs:

- `REPORT.md`: per-run counts, median and p95 acoustic proxy; paired difference and bootstrap interval where supported.
- `summary.json`: conditions, full recorded metadata, hashes of raw inputs, warnings, threshold sensitivity, comparison details.
- `trials.csv`: every attempt (including no-press timeouts), matched or rejected, with separate sequence status, press/release callbacks, hold duration, acoustic candidates and rejection reasons.
- `review-001.html`, etc.: local, self-contained raw-waveform and envelope plots for every trial. Full-cycle plots show press/release callbacks, acoustic onsets and cue-request markers; onset detail uses a fixed window. Open each file in a browser; expand trials to inspect matching. No external scripts or network calls.

Automatic acceptance is provisional. Inspect waveforms, especially negative values, outliers and rejected trials. To exclude an identifiable artifact after review, preserve the reason in a CSV:

```csv
run_id,trial,reason
ACTUAL-RUN-UUID,12,Audible table bump during this press
```

Then rerun with `--exclude exclusions.csv`. Keep both original and reviewed outputs. Never exclude an observation merely because its latency is inconvenient.

The comparison requires complete matched blocks, at least 30 accepted presses/run, at least 80% matching, stable threshold estimates, no capture warnings, known firmware, and matching physical unit/audio/phone metadata. Five complete pairs are the minimum for a bootstrap interval; **plan ten pairs**. A failed comparison still writes per-run diagnostics and exits with status 2. The protocol explains these practical QA thresholds and their limits.

## Capture and analysis details

- A dedicated serial `userInteractive` GameController queue timestamps callbacks before logging or updating the UI. This uses `GCExtendedGamepad.valueChangedHandler`; it is not a raw HID packet trace. Multiple element changes can share a framework timestamp, and the framework may coalesce input.
- Microphone capture uses `AVAudioEngine`, a `.record` / `.measurement` audio session, and the built-in input. Preferences are 48 kHz and 5 ms; actual values are recorded rather than assumed. The engine tap may deliver larger buffers.
- Controller callbacks and microphone buffer host timestamps are converted using `AVAudioTime.seconds(forHostTime:)`, based on `mach_absolute_time`. Audio callback arrival time is also stored for diagnostics but is **not** used as the sound time. No automatic `inputLatency` subtraction is applied; doing so without establishing timestamp semantics could double-correct an offset.
- `audio.f32le` is mono Float32 little-endian, channel 0. `run.json` maps each buffer’s sample offset, host timestamp, sample time, and rate. Raw files stay available in Files → On My iPhone → Timing Lab → TimingRuns, alongside export ZIPs.
- Analyzer 2.0 uses a 0.5 ms derivative-RMS envelope with a significant-burst threshold and a lower onset threshold. Noise is measured from the final 750 ms before arming when available, otherwise the whole-run median/MAD (legacy fallback). The default seed/onset floors are 0.001/0.0002; the MAD multipliers are 6/3. Sensitivity scales both floors and multipliers by 4/6 and 8/6, rather than silently keeping the same floor. The rules are fixed in source, not adjusted per controller or expected result. Noisier preparation relative to the run blocks comparison.
- Lower-threshold islands join only gaps of at most 2 ms. A substantial burst with a separate weak precursor within 15 ms is ambiguous, not a slow input. Multiple substantial bursts are rejected instead of selecting whichever is closest to the callback. Matching remains within −150/+120 ms; missing, long, shared, incomplete-window and release-ambiguous candidates are rejected. The finite window cannot characterize arbitrarily delayed/missing callbacks.
- Guided sequencing is audited against raw press/release events; early release, incomplete attempts and unassigned presses remain visible. The release sound is a separate diagnostic; its absence does not disqualify an otherwise valid press sound. Neither sound establishes electrical activation. All old schema-1 exports remain readable; app 1.1 adds optional `guidedTrials`/`cueMarkers` and versioned metadata.
- Runs with missing clocks, sample count/rate discontinuities, or host boundary gaps over 2 ms are rejected. Smaller boundary errors are reported. A 0.5 ms analysis bin or 48 kHz sampling **does not establish 0.5 ms or 21 µs measurement accuracy**.
- Captures stop on connection changes, audio interruptions/route changes, backgrounding, critical thermal state, or five minutes. The app preserves warnings. Avoid screen locking and opening Control Center during an armed run.
- Source implementation is in `App/`; portable recording types and ZIP encoding are in `Sources/TimingCore/`; analysis is in `analysis/`.

## Validate the software

```sh
sh check.sh
```

This runs Swift checks of quantiles, CRC32, ZIP interoperability and JSON round-trip; Swift syntax parsing; project/plist validation; and Python tests of known synthetic offsets, ambiguous events, missing/discontinuous clocks, negative values, export, and paired inference. `swift test` is also available when XCTest is installed with Xcode. The checks do not substitute for an iPhone pilot, SDK typechecking, or calibration.

Before relying on new data, verify on-device controller connectivity, mic permissions and route, background/disconnect behavior, export integrity, waveform clarity, Game Mode availability, and repeated baseline stability. If those checks fail, retain diagnostics and fix the capture before drawing conclusions.

## References

- [Apple: Game Mode](https://support.apple.com/en-us/105118) describes doubled Bluetooth sampling on supported games/devices. It does not promise a universally negotiated 7.5 ms interval for every controller.
- [Apple: AVAudioTime](https://developer.apple.com/documentation/avfaudio/avaudiotime) describes audio sample and host-time representations.
- [Apple: controller handlerQueue](https://developer.apple.com/documentation/gamecontroller/gcdevice/handlerqueue) controls delivery of input handlers.
- [Apple: audio session preferences](https://developer.apple.com/library/archive/qa/qa1631/_index.html) explains that requested buffer duration and sample rate are preferences; read actual values after activation.
- [Apple: LSSupportsGameMode](https://developer.apple.com/documentation/bundleresources/information-property-list/lssupportsgamemode). This project opts in; record actual observed activation. Opt-in is not proof of an interval or of Game Mode activation on a specific OS build.

## Reviewing a detector update

Keep original ZIPs and analyzer-1.0 results unchanged. Write analyzer-2.0 results to a new directory. Reanalyze both conditions with the same analyzer version; changes in accepted counts are not new hardware measurements. Review every pilot waveform, including rejections. Noisy preparation, changed sound identity, unequal rejection rates or poor same-condition repeatability can invalidate a comparison even when its median looks stable.
