# Protocol: iPhone wired/Bluetooth controller timing

## Decision and endpoint

Determine whether changing the **same physical controller** between wired and Bluetooth produces a reproducible difference in input delivery to an iPhone app, relative to an acoustic reference. This is an exploratory experiment without an electrical actuation sensor. A small apparent effect needs independent validation before an executive claim about absolute controller latency.

Primary endpoint: the mean across matched blocks of `(Bluetooth run median acoustic proxy − wired run median acoustic proxy)`, in milliseconds. Report each block’s difference, its range, and a bootstrap 95% interval across blocks. Also report per-run median/p95, matched counts, rejection reasons, and threshold sensitivity. Treat p95/p99 as matched-sample descriptive quantiles, not established tail latency of the device.

## What the clock difference contains

Let `t_e` be electrical switch closure, `t_c` the mechanical sound emission, `L` the electrical-input-to-app-callback delay, `d` the acoustic travel delay, and `b` the microphone timestamp bias. The observed proxy is:

```
P = (t_e + L) − (t_c + d + b)
  = L + (t_e − t_c) − d − b
```

Within the same unit/button, an average paired difference can estimate the input-path change **if** mechanics, position and microphone timing remain stable between conditions. The experiment does not separately identify these terms. Different controllers have different click-to-switch relationships. A cable or a changed grip can also change acoustic coupling. A paired test reduces these problems but does not prove they cancel.

Audio timing avoids display and speaker-output latency. It still depends on the microphone capture clock being valid and sufficiently consistent. Recording high sample-rate audio is not calibration. The app records `inputLatency` for inspection and does not assume it is an additional correction to the timestamp.

## Study plan

### Controller matrix

Use the same physical controller and button for a wired/Bluetooth pair, and verify that the actual controller/phone combination supports both connections. Record the firmware version and observed Game Mode state. No controller firmware capability is assumed by these presets.

| Condition | Purpose | Reference within the same physical unit |
|---|---|---|
| Wired | Baseline | Bluetooth, with the same observed Game Mode state where supported |
| Bluetooth | Transport comparison | Wired |
| Bluetooth, Game Mode observed On | Whole-mode comparison | Bluetooth, Game Mode observed Off |
| Bluetooth, Game Mode observed Off | Whole-mode control | Bluetooth, Game Mode observed On |

First pilot each supported condition with 50 guided attempts. Follow the visual cues; the app requires a complete down/hold/up sequence and saves invalid attempts too. Hold Game Mode state constant within wired/Bluetooth pairs where supported. If it differs, report the combined condition difference, not a transport-only effect.

The Bluetooth Game Mode off/on comparison changes an OS mode that may also affect scheduling. It cannot attribute the entire difference to Bluetooth timing. A verified protocol interval requires separate diagnostics; this app only records the operator's mode observation. Do not assume different controller families have identical protocol behavior.

Cross-controller acoustic values have different mechanical reference offsets. Use within-unit differences for the primary experiment. A precise cross-controller electrical-latency ranking requires a common actuation reference or separate calibration.

### Collection sequence

1. **Pilot:** one same-condition repeat and one wired/Bluetooth pair, 50 presses/run. Review all pilot waveforms. Establish an audible, isolated down-click and a separated release click. Confirm negative or unusual values have identifiable acoustic causes. If clicks are consistently ambiguous, stop using this method for that button.
2. **Repeatability baseline:** at least three repeats of the same condition. Keep the phone on the same surface, at the same distance and orientation to the button. Use the same operator and grip. If setup variation is comparable to the proposed transport effect, the method does not yet resolve it.
3. **Primary comparison:** ten paired blocks, 50 presses per condition per block; 1,000 presses in total. Each block contains exactly one wired and one Bluetooth run. Use balanced order: five wired-first and five Bluetooth-first blocks, randomly ordered in advance. Record actual run order and any breaks in notes; don't choose order from intermediate results.
4. **Optional Game Mode comparison:** a separate ten-block experiment, same controller in Bluetooth, Game Mode observed On vs Off. This isolates an OS-mode change as a whole, including scheduling effects. It does not isolate the Bluetooth interval. Keep it separate from the primary wired/Bluetooth comparison.
5. **Other controllers:** repeat within each unit with a supported wired mode. Never pool unlike units into one acoustic estimate. Test multiple units/phones later if the conclusion must generalize beyond the hardware in hand.

Use labels such as `Pro wired`, `Pro Bluetooth`, or `DualSense Bluetooth GM on` consistently. Give the same two runs a paired block ID, then advance the ID. Unit IDs name the physical specimen, not just the model. Enter actual firmware; unknown firmware allows exploratory per-run analysis but blocks the strict paired comparison.

Record phone model/OS build (automatic), physical unit/firmware, exact connection and cable, Game Mode observation, button, grip/position, phone case, app build, operator, room/surface, and any audio-route changes. The app automatically records route, buffer/sample rate, thermal states and Low Power Mode. Use the same settings across comparison runs, allow the phone to settle after a connection change, and avoid charging or thermal drift across conditions.

Game Mode must be observed before arming. The app does not read or set the negotiated controller interval. Do not label a condition “7.5 ms measured” from an OS setting, a controller specification, or the app’s callback cadence. If you cannot verify the interval independently, call it “Bluetooth, Game Mode observed On.”

## Acoustic review and quality gates

Analyzer 2.0 matching and thresholds are fixed in source and included in every output. Substantial-burst seeds and lower-threshold onset islands are detected without choosing by proximity to the controller callback. A weak separate precursor within 15 ms is flagged; lower-threshold gaps exceeding 2 ms separate islands. The default result is primary; 4/6 and 8/6 scaling of both threshold floors and MAD multipliers assesses sensitivity. See README for exact parameters. Preparation noise is measured before arming and frozen for each run; preparation that is much noisier than the rest of the run blocks comparison. These thresholds have not been calibrated to electrical switch closure. Practical gates require ≥30 matched presses, ≥80% matching, ≤1 ms spread of threshold-specific medians, low clipping, matching setup metadata, and no capture warnings. These thresholds are exploratory quality controls, not proof of reference accuracy or statistical power.

Inspect the full pilot and, for later runs, all rejected trials, all extreme/negative values, and an evenly distributed sample of ordinary accepted trials. Where ambiguity persists, review the full recording. Plot files show the full-cycle raw waveform and the derivative-RMS envelope used by detection, with press/release callbacks and cue-request markers. Raw audio and the per-buffer timeline remain available. Cue-request timestamps are not display-presentation timestamps and are not latency origins. Release-sound matching is diagnostic only, not a requirement that every button sound on release. Do not resolve multiple clicks by selecting the one nearest the controller callback: that would favor low measured latency by construction.

The finite matching window is not a latency bound. A delayed event outside it becomes unmatched; therefore matched-only results can underestimate tails. Report rejection counts by condition. High or unequal rejection rates, or a change in which sound is selected across transports, undermine the comparison even when accepted-trial medians look convincing. Adjusting the algorithm is a new analysis version; retain the original results and rationale rather than silently tuning a result.

The bootstrap resamples complete paired blocks, not individual button presses, to avoid treating hundreds of temporally related presses as independent experimental runs. At least five eligible pairs are required to show an interval; ten are recommended for the first exploratory study. These numbers are practical starting points, not a power calculation. The interval reflects variation among sampled blocks and assumes those blocks reasonably represent the session; it excludes systematic clock/mechanical bias and does not establish general performance across units or users.

## Numerical expectation from an interval model

For input arriving uniformly within an ideal periodic interval `T`, with immediate service at the next opportunity and no other delay, waiting time is uniform on `[0, T)`:

| Assumed interval | Mean interval wait | p95 interval wait | Upper bound of interval wait |
|---|---:|---:|---:|
| 15 ms | 7.500 ms | 14.250 ms | <15 ms |
| 7.5 ms | 3.750 ms | 7.125 ms | <7.5 ms |

Halving the interval reduces the **modeled mean interval contribution by 3.750 ms**. It does not mean 7.5 ms total Bluetooth latency or a measured 3.75 ms gap to wired. Controller scanning/debounce, firmware/report scheduling, radio/USB service, retries, OS processing and callback delivery still contribute. Actual protocol behavior may not match this simplified model.

[Apple says Game Mode doubles Bluetooth sampling](https://support.apple.com/en-us/105118); that does not by itself establish either interval for a particular Xbox, DualSense or Backbone Pro/firmware combination. A connection-interval claim needs host/controller diagnostics or a protocol trace beyond this harness.

## Reporting results

Use the following only after collecting and reviewing real runs; the brackets are deliberately unfilled:

> On [phone / OS build], [physical controller / firmware] showed a [X] ms difference in median acoustic-click-to-app callback timing between [exact conditions], averaged over [N] paired blocks. The block-bootstrap 95% repeatability interval was [L, U] ms. We matched [A/B] presses, with [rejection counts] and [threshold sensitivity]. This is a within-unit acoustic-reference measurement; electrical actuation timing and the negotiated Bluetooth interval were not directly measured.

Add the raw exports, analyzer version/parameters, per-run results, matching review, and execution conditions. A mean difference alone is insufficient when tails or variability differ materially.

To claim **absolute electrical input latency**, use an electrical actuation reference with a validated shared timebase, or corroborate with an independently calibrated hardware fixture. Screen-based tests answer button-to-photon responsiveness and include display/engine delays. A click-to-beep test includes the output-audio path. Neither measures transport alone without controlling those terms.

To claim **perceptibility**, conduct a separate randomized, blinded interaction test in representative games (for example, a within-controller test with controlled injected delay). Report discrimination/performance and user variability. A measured timing difference, or a universal “below X ms is imperceptible” threshold, is not enough.
