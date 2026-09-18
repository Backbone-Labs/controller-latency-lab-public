# Technical review notes

This controller-only research harness measures an uncalibrated acoustic-click-to-app-callback difference. It does not establish electrical switch-to-app latency, input-to-photon latency, or a controller transport interval. No hardware result dataset is published here.

## Code entry points

- `App/Capture.swift`: `HostClock`, the microphone tap, and `ControllerCapture` callback timestamping.
- `App/ControllerTimingLabApp.swift`: setup, guided capture, and run metadata.
- `Sources/TimingCore/GuidedSequence.swift`: press/hold/release sequencing and invalid-attempt records.
- `analysis/analyze.py`: per-buffer audio timeline, transient detector, exclusions, and paired analysis gates.
- `PROTOCOL.md`: reference-bias model and comparison protocol.

## Timing method

The first operation in `GCExtendedGamepad.valueChangedHandler` records host time using `mach_absolute_time()` converted with `AVAudioTime.seconds(forHostTime:)`. The handler runs on a dedicated serial `userInteractive` queue. Both press and release changes are logged. The framework's `lastEventTimestamp` is saved separately; its epoch and exact event meaning are not assumed.

The microphone uses `AVAudioEngine` with a `.record` / `.measurement` session and the built-in input port. Preferred settings are 48 kHz and a 5 ms I/O duration; actual values are logged. For each audio sample, the analyzer uses the tap buffer's `AVAudioTime.hostTime` plus the sample offset divided by the sample rate. Callback arrival is diagnostic only. The app does not explicitly select a built-in microphone data source. `inputLatency` is recorded without automatic subtraction because the residual offset relative to the buffer timestamp is not calibrated.

Silent visual cues separate button presses from releases. Cue-request timestamps are not display-presentation timestamps or measurement origins. Selecting a Game Mode label only records the operator's observation; this harness neither controls Game Mode nor verifies the negotiated Bluetooth interval. `isAttachedToDevice` metadata describes attachment/form factor and does not independently establish USB transport.

## Known analysis limitations

Clicks can occur before or after electrical activation. Multiple acoustic components, handling noise, and a weak intended click can make sound identity ambiguous. A qualifying later burst can be selected if an earlier competing burst falls below the seed threshold; threshold stability of a median does not rule out this failure. Manual waveform review is required, including accepted candidates. Do not replace an ambiguous match with whichever sound is closest to the callback.

Per-trial acceptance, rejection reasons, sensitivity, and original raw exports should be retained. Negative values are not automatically erroneous. Matched-sample tails can be biased by the finite search window and unmatched trials. More repetitions alone cannot remove an uncalibrated acoustic or microphone reference bias.

## Questions for platform reviewers

1. For an input-node tap in this session configuration, how does the buffer host timestamp relate to acoustic arrival at the built-in microphone? Which input path delays are represented or compensated, and is any remaining correction using `inputLatency` appropriate?
2. Which supported GameController API and timestamp should be used to distinguish report receipt, framework processing, and handler delivery? Is there a supported diagnostic for buffering or coalescing in this path?
3. Which diagnostics can verify Game Mode activation and the effective controller connection/report interval? Could this audio-session configuration change the scheduling or timing behavior being measured?

The first goal is to validate these timestamp assumptions before treating small acoustic differences as changes in electrical input latency.
