#!/usr/bin/env python3
"""Standard-library analysis of Controller Timing Lab exports; no network access.

Reports an acoustic-click-to-callback proxy, never absolute electrical latency.
Use --help for examples. Algorithm and thresholds are intentionally inspectable.
"""
import argparse
import array
import bisect
import csv
import hashlib
import html
import json
import math
from pathlib import Path
import random
import statistics
import sys
import zipfile

VERSION = "2.0"
PRE = 0.150
POST = 0.120
BIN_SECONDS = 0.0005
MERGE_SECONDS = 0.002
PRECURSOR_SECONDS = 0.015
SEED_THRESHOLD = 0.001
MAX_TRANSIENT_SECONDS = 0.060
MIN_THRESHOLD = 0.0002


def quantile(values, p):
    values = sorted(values)
    if not values:
        return None
    position = (len(values) - 1) * p
    lo = int(position)
    hi = min(lo + 1, len(values) - 1)
    return values[lo] + (values[hi] - values[lo]) * (position - lo)


def summary(values):
    return {"n": len(values), "mean_ms": statistics.mean(values) if values else None,
            "median_ms": quantile(values, .5), "p05_ms": quantile(values, .05),
            "p95_ms": quantile(values, .95), "p99_ms": quantile(values, .99)}


def load_run(path):
    path = Path(path)
    if path.is_dir():
        raw_json = (path / "run.json").read_bytes()
        raw_audio = (path / "audio.f32le").read_bytes() if (path / "audio.f32le").exists() else b""
    else:
        with zipfile.ZipFile(path) as archive:
            # Read exact members, never extract arbitrary paths.
            raw_json = archive.read("run.json")
            raw_audio = archive.read("audio.f32le") if "audio.f32le" in archive.namelist() else b""
    record = json.loads(raw_json)
    if record.get("schemaVersion") != 1:
        raise ValueError("Unsupported or absent schemaVersion")
    audio = array.array("f")
    if len(raw_audio) % 4:
        raise ValueError("Audio length is not a multiple of Float32")
    audio.frombytes(raw_audio)
    if sys.byteorder != "little":
        audio.byteswap()
    return record, audio, {"run_json_sha256": hashlib.sha256(raw_json).hexdigest(),
                           "audio_sha256": hashlib.sha256(raw_audio).hexdigest()}


def audio_map(record, audio):
    chunks = record.get("audioChunks", [])
    if not chunks or not audio:
        raise ValueError("No microphone samples; event diagnostics only")
    cursor, end, previous_sample_end, rate = 0, None, None, None
    max_gap = 0.0
    for chunk in chunks:
        host, sr = chunk.get("hostSeconds"), chunk["sampleRate"]
        if host is None or not math.isfinite(host) or not math.isfinite(sr) or sr <= 0:
            raise ValueError("Invalid audio clock or sample rate")
        if chunk["sampleOffset"] != cursor or chunk["frameCount"] <= 0:
            raise ValueError("Audio sample offsets are not contiguous")
        if rate is not None and rate != sr:
            raise ValueError("Sample rate changed during run")
        if end is not None:
            max_gap = max(max_gap, abs(host - end))
            if abs(host - end) > .002:
                raise ValueError("Audio host timeline gap/overlap exceeds 2 ms")
        sample_time = chunk.get("sampleTime")
        if sample_time is not None and previous_sample_end is not None and sample_time != previous_sample_end:
            raise ValueError("Audio sample-time discontinuity")
        previous_sample_end = sample_time + chunk["frameCount"] if sample_time is not None else None
        rate, cursor = sr, cursor + chunk["frameCount"]
        end = host + chunk["frameCount"] / sr
    if cursor != len(audio) or any(not math.isfinite(x) for x in audio):
        raise ValueError("Audio sample count mismatch or nonfinite samples")
    offsets = [c["sampleOffset"] for c in chunks]

    def time_at(index):
        chunk = chunks[bisect.bisect_right(offsets, index) - 1]
        return chunk["hostSeconds"] + (index - chunk["sampleOffset"]) / chunk["sampleRate"]

    return time_at, rate, max_gap * 1000


def envelope(audio, rate, time_at):
    width = max(1, round(rate * BIN_SECONDS))
    values, times = [], []
    previous = audio[0]
    for offset in range(0, len(audio), width):
        energy = 0.0
        segment = audio[offset:offset + width]
        for sample in segment:
            energy += (sample - previous) ** 2
            previous = sample
        values.append(math.sqrt(energy / len(segment)))
        times.append(time_at(offset))
    baseline = statistics.median(values)
    mad = statistics.median(abs(v - baseline) for v in values)
    return times, values, baseline, mad, width / rate


def transients(times, values, baseline, mad, bin_seconds, multiplier):
    # Seed on a substantial burst; trace back within its low-threshold island.
    # Never pick a burst based on distance to the controller callback.
    scale = multiplier / 6
    high = max(SEED_THRESHOLD * scale, baseline + multiplier * 1.4826 * mad)
    low = max(MIN_THRESHOLD * scale, baseline + multiplier * 0.5 * 1.4826 * mad)
    islands = []
    for t, v in zip(times, values):
        if v <= low:
            continue
        if islands and t - islands[-1]["end"] <= MERGE_SECONDS:
            islands[-1]["end"] = t + bin_seconds
            islands[-1]["peak"] = max(islands[-1]["peak"], v)
        else:
            islands.append({"start": t, "end": t + bin_seconds, "peak": v})
    clusters = []
    for i, island in enumerate(islands):
        if island["peak"] <= high:
            continue
        precursor = i > 0 and island["start"] - islands[i - 1]["end"] <= PRECURSOR_SECONDS
        # A separate low-level precursor makes the physical onset ambiguous.
        ambiguous = precursor and islands[i - 1]["peak"] <= high
        clusters.append({**island, "ambiguous": ambiguous})
    return clusters, high


def trial_specs(record):
    presses = [e for e in record.get("events", []) if e.get("selectedPress")]
    button = record["configuration"]["button"]
    releases = sorted(e["callbackHostSeconds"] for e in record["events"]
                      if e["element"] == button and e.get("pressed") is False)
    press_times = sorted(e["callbackHostSeconds"] for e in presses)
    def release_after(t):
        if t is None: return None
        i = bisect.bisect_right(releases, t)
        j = bisect.bisect_right(press_times, t)
        return releases[i] if i < len(releases) and (j == len(press_times) or releases[i] < press_times[j]) else None
    guided = record.get("guidedTrials")
    if guided is None:
        return [dict(number=i, pressHostSeconds=e["callbackHostSeconds"],
                     releaseHostSeconds=release_after(e["callbackHostSeconds"]), issues=[])
                for i, e in enumerate(presses, 1)], releases
    specs = []
    assigned = set()
    for original in guided:
        trial = dict(original); trial["issues"] = list(trial.get("issues", []))
        t = trial.get("pressHostSeconds"); up = trial.get("releaseHostSeconds")
        issues = trial["issues"]
        if t is not None:
            if t in assigned or t not in press_times: issues.append("press_event_mismatch")
            assigned.add(t)
            if up != release_after(t): issues.append("release_event_mismatch")
            cue = trial.get("cueHostSeconds")
            if cue is None or t < cue: issues.append("press_before_cue")
            release_cue = trial.get("releaseCueHostSeconds")
            if up is not None and (release_cue is None or up < release_cue): issues.append("early_release")
        elif not issues: issues.append("missing_press_event")
        if trial.get("endHostSeconds") is None: issues.append("incomplete_trial")
        specs.append(trial)
    # A malformed or incomplete guided export must not hide raw presses.
    for e in presses:
        if e["callbackHostSeconds"] not in assigned:
            specs.append(dict(number=len(specs) + 1, pressHostSeconds=e["callbackHostSeconds"],
                              releaseHostSeconds=release_after(e["callbackHostSeconds"]), issues=["unassigned_press"]))
    return specs, releases


def match_trials(record, clusters, first, last, excluded):
    specs, releases = trial_specs(record)
    cluster_starts = [c["start"] for c in clusters]
    rows, assignments = [], {}
    for trial in specs:
        callback = trial.get("pressHostSeconds"); release = trial.get("releaseHostSeconds")
        issues = list(trial.get("issues", []))
        if callback is not None and not math.isfinite(callback): issues.append("nonfinite_callback")
        if callback is not None and release is None: issues.append("missing_release_event")
        if callback is not None and release is not None and release - callback <= POST:
            issues.append("release_inside_search_window")
        # Reserve candidate ownership even for invalid sequences, so a duplicate press
        # cannot reuse its neighbor's sound merely because that neighbor was rejected.
        if callback is not None and math.isfinite(callback):
            own = [j for j, c in enumerate(clusters) if c["end"] >= callback-PRE and c["start"] <= callback+POST]
            if len(own) == 1: assignments.setdefault(own[0], []).append(len(rows))
        row = {"run_id": record["id"], "trial": trial["number"], "callback_host_s": callback,
               "release_host_s": release, "click_host_s": None, "release_click_host_s": None,
               "release_proxy_ms": None, "release_acoustic_status": "not_detected",
               "hold_ms": (release - callback) * 1000 if callback is not None and release is not None else None,
               "sequence_status": "invalid" if issues else "passed",
               "sequence_issues": ";".join(dict.fromkeys(issues)),
               "acoustic_proxy_ms": None, "status": "rejected", "reason": ""}
        if trial["number"] in excluded: row["reason"] = "operator_excluded"
        elif issues: row["reason"] = issues[0]
        elif callback is None: row["reason"] = "missing_press_event"
        else:
            lo, hi = callback - PRE, callback + POST
            if lo < first or hi > last: row["reason"] = "incomplete_audio_window"
            elif any(lo <= t <= hi for t in releases[bisect.bisect_left(releases, lo):bisect.bisect_right(releases, hi)]):
                row["reason"] = "release_inside_search_window"
            else:
                start = max(0, bisect.bisect_left(cluster_starts, lo) - 1)
                end = bisect.bisect_right(cluster_starts, hi)
                candidates = [j for j in range(start, end) if clusters[j]["end"] >= lo]
                if len(candidates) != 1:
                    row["reason"] = "no_transient" if not candidates else "multiple_transients"
                else:
                    j = candidates[0]; click = clusters[j]
                    if click["end"] - click["start"] > MAX_TRANSIENT_SECONDS or click["start"] < lo:
                        row["reason"] = "long_or_partial_transient"
                    elif click.get("ambiguous"):
                        row["reason"] = "ambiguous_onset"
                    else:
                        row.update(status="accepted", reason="algorithm_candidate",
                                   click_host_s=click["start"], acoustic_proxy_ms=(callback - click["start"]) * 1000)
        # Release audio is a diagnostic, not a condition for accepting press audio.
        if release is not None:
            rc = [c for c in clusters if release - PRE <= c["start"] <= release + POST]
            if len(rc) == 1 and not rc[0].get("ambiguous") and rc[0]["end"] - rc[0]["start"] <= MAX_TRANSIENT_SECONDS:
                row.update(release_click_host_s=rc[0]["start"], release_proxy_ms=(release-rc[0]["start"])*1000,
                           release_acoustic_status="candidate")
            elif rc: row["release_acoustic_status"] = "ambiguous"
        rows.append(row)
    for indices in assignments.values():
        if len(indices) > 1:
            for i in indices:
                rows[i].update(status="rejected", reason="transient_shared_by_multiple_presses", acoustic_proxy_ms=None)
    return rows


def analyze(record, audio, excluded=()):
    events = record.get("events", [])
    timestamps = sorted(set(e["frameworkEventTimestamp"] for e in events if math.isfinite(e["frameworkEventTimestamp"])))
    intervals = [(b - a) * 1000 for a, b in zip(timestamps, timestamps[1:]) if b > a]
    result = {"run_id": record["id"], "created_utc": record.get("createdUTC"),
              "configuration": record["configuration"], "metadata": record["metadata"],
              "warnings": list(record.get("warnings", [])), "stop_reason": record.get("stopReason"),
              "event_change_intervals_ms_NOT_poll_rate": summary(intervals),
              "selected_presses": sum(bool(e.get("selectedPress")) for e in events),
              "comparison_eligible": False, "definition": "Uncalibrated callback minus acoustic transient timestamp (ms)."}
    try:
        time_at, rate, max_gap_ms = audio_map(record, audio)
    except ValueError as error:
        result["audio_error"] = str(error)
        return result, [], None
    times, values, baseline, mad, bin_seconds = envelope(audio, rate, time_at)
    arm = record.get("armHostSeconds")
    noise = [v for t, v in zip(times, values) if arm is not None and arm - 0.75 <= t < arm]
    run_baseline = baseline
    if len(noise) >= 500:
        if statistics.median(noise) > max(MIN_THRESHOLD, run_baseline * 4):
            result["warnings"].append("Preparation audio was much noisier than the run; repeat with a quiet preparation period before comparing.")
        baseline = statistics.median(noise)
        mad = statistics.median(abs(v - baseline) for v in noise)
    result["noise_reference"] = "pre-arm 0.75 seconds" if len(noise) >= 500 else "whole-run median (legacy/fallback)"
    result.update(sample_rate=rate, audio_max_boundary_gap_ms=max_gap_ms, onset_bin_ms=bin_seconds * 1000,
                  clipped_sample_fraction=sum(abs(x) >= .999 for x in audio) / len(audio))
    sensitivity, default_rows = {}, []
    for multiplier in (4, 6, 8):
        clusters, threshold = transients(times, values, baseline, mad, bin_seconds, multiplier)
        rows = match_trials(record, clusters, times[0], time_at(len(audio) - 1), set(excluded))
        measurements = [r["acoustic_proxy_ms"] for r in rows if r["status"] == "accepted"]
        sensitivity[str(multiplier)] = {**summary(measurements), "threshold": threshold}
        if multiplier == 6:
            default_rows = rows
    accepted = [r["acoustic_proxy_ms"] for r in default_rows if r["status"] == "accepted"]
    result["acoustic_proxy_ms"] = summary(accepted)
    result["threshold_sensitivity_MAD"] = sensitivity
    result["attempted_trials"] = len(default_rows)
    result["sequence_valid_trials"] = sum(r["sequence_status"] == "passed" for r in default_rows)
    result["guided"] = record.get("guidedTrials") is not None
    result["rejected_presses"] = len(default_rows) - len(accepted)
    result["acceptance_fraction"] = len(accepted) / len(default_rows) if default_rows else 0
    medians = [v["median_ms"] for v in sensitivity.values() if v["median_ms"] is not None]
    sensitivity_spread = max(medians) - min(medians) if medians else None
    result["threshold_median_spread_ms"] = sensitivity_spread
    # Prespecified practical QA gates, not a statistical guarantee of validity.
    if len(accepted) < 30:
        result["warnings"].append("Fewer than 30 matched presses; excluded from paired comparison.")
    if result["acceptance_fraction"] < .8:
        result["warnings"].append("Less than 80% matched; selection bias may be material.")
    if len(medians) != 3 or sensitivity_spread is None or sensitivity_spread > 1:
        result["warnings"].append("Acoustic onset is threshold-sensitive (>1 ms or missing estimate); inspect capture.")
    if result["clipped_sample_fraction"] > .0001:
        result["warnings"].append("Audio clipping detected; increase microphone distance and repeat.")
    if record.get("stopReason") not in ("Target reached", "Operator stopped"):
        result["warnings"].append("Run did not end normally.")
    if record.get("guidedTrials") is not None and record["metadata"].get("setupConfirmed") != "true":
        result["warnings"].append("Guided run lacks operator setup confirmation.")
    result["comparison_eligible"] = not result["warnings"]
    return result, default_rows, (times, values)


COMPATIBLE_CONFIG = ("unitID", "firmware", "button", "microphone")
COMPATIBLE_META = ("harnessVersion", "deviceModel", "osVersion", "osBuild", "controllerVendor",
                   "controllerProductCategory", "audioCategory", "audioMode", "audioSampleRate",
                   "audioTapSampleRate", "audioTapChannels", "audioSelectedChannel", "audioInputPorts", "audioOutputPorts",
                   "audioIOBufferSeconds", "audioInputLatencySeconds", "lowPowerMode")


def paired_comparison(runs, labels, seed=2026):
    """Bootstrap matched block median differences. Never bootstrap individual presses."""
    left, right = labels
    if left == right:
        raise ValueError("Comparison needs two distinct condition labels")
    eligible = [r for r in runs if r["configuration"]["condition"] in labels and r["comparison_eligible"]]
    if not eligible:
        raise ValueError("No eligible runs for these condition labels")
    reference = eligible[0]
    for run in eligible:
        for section, keys in (("configuration", COMPATIBLE_CONFIG), ("metadata", COMPATIBLE_META)):
            for key in keys:
                value = run[section].get(key)
                if value is None or str(value).strip().lower() in ("", "unknown"):
                    raise ValueError(f"Missing/unknown matching field {key}; fill metadata before comparing")
                if value != reference[section].get(key):
                    raise ValueError(f"Incompatible {key}: compare one physical unit and recording setup at a time")
    for label in labels:
        rows = [r for r in eligible if r["configuration"]["condition"] == label]
        for field in ("transport", "gameMode"):
            if len({r["configuration"].get(field) for r in rows}) > 1:
                raise ValueError(f"Condition {label} has inconsistent {field}")
    blocks = {}
    for run in eligible:
        config = run["configuration"]; block_id = config.get("pairID")
        if not block_id:
            raise ValueError("Every run needs a paired block ID")
        block = blocks.setdefault(block_id, {})
        if config["condition"] in block:
            raise ValueError(f"Duplicate condition in paired block {block_id}; use unique block IDs")
        block[config["condition"]] = run["acoustic_proxy_ms"]["median_ms"]
    complete = [{"block_id": key, "difference_ms": block[right] - block[left]} for key, block in sorted(blocks.items()) if left in block and right in block]
    differences = [b["difference_ms"] for b in complete]
    result = {"definition": f"{right} minus {left}; difference between run medians of the acoustic proxy",
              "complete_blocks": complete, "incomplete_blocks": [key for key, block in blocks.items() if len(block) != 2],
              "mean_paired_difference_ms": statistics.mean(differences) if differences else None,
              "minimum_block_difference_ms": min(differences) if differences else None,
              "maximum_block_difference_ms": max(differences) if differences else None,
              "bootstrap_95_interval_ms": None, "seed": seed,
              "interpretation": "Within-unit, within-session repeatability only. Does not include shared systematic acoustic/clock bias, prove transport-only latency, or establish perception."}
    if len(differences) >= 5:
        rng = random.Random(seed)
        boot = [statistics.mean(rng.choices(differences, k=len(differences))) for _ in range(10000)]
        result["bootstrap_95_interval_ms"] = [quantile(boot, .025), quantile(boot, .975)]
    else:
        result["warning"] = "At least 5 complete eligible pairs required for interval; plan 10 pairs."
    return result


def review_html(run, rows, env, record=None, audio=None):
    def esc(value): return html.escape(str(value))
    parts = ["<!doctype html><meta charset='utf-8'><meta name='viewport' content='width=device-width'><title>Acoustic trial review</title><style>body{font:16px system-ui;max-width:1080px;margin:32px auto;padding:0 18px;background:#f7f8fa;color:#17222e}summary{padding:12px;cursor:pointer}details{border-bottom:1px solid #ccc}svg{width:100%;background:white}text{font:12px system-ui}.note{color:#526070}button{padding:8px;margin:8px}</style>",
        f"<h1>Acoustic trial review · analyzer {VERSION}</h1><p>{esc(run['configuration']['condition'])} · {esc(run['run_id'])}</p>",
        "<p>Acoustic proxy; electrical activation is unknown. Red = press callback; purple = Release callback; green = chosen acoustic onset. Cue markers are UI requests, not timing references. Each plot scales independently.</p>",
        "<button onclick=\"document.querySelectorAll('details').forEach(x=>x.open=true)\">Expand all trials</button>"]
    if not env: return "\n".join(parts)
    times, values = env
    time_at = audio_map(record, audio)[0] if record is not None and audio else None
    offsets = [c["hostSeconds"] for c in record["audioChunks"]] if time_at else []
    def sample_index(t):
        i = max(0, bisect.bisect_right(offsets, t) - 1); c = record["audioChunks"][i]
        return max(0, min(len(audio), c["sampleOffset"] + int((t-c["hostSeconds"])*c["sampleRate"])))
    def plot(row, lo, hi, raw=False):
        duration = max(.001, hi-lo)
        x = lambda t: 30 + (t-lo)/duration*900
        drawing = []
        if raw and time_at:
            first, last = sample_index(lo), sample_index(hi)
            step = max(1, (last-first)//1200)
            maximum = max((abs(v) for v in audio[first:last]), default=1) or 1
            paths = []
            for i in range(first, last, step):
                chunk = audio[i:min(last,i+step)]
                paths.append(f"M{x(time_at(i)):.1f},{85-60*min(chunk)/maximum:.1f}V{85-60*max(chunk)/maximum:.1f}")
            drawing.append(f"<path d='{' '.join(paths)}' stroke='#245c88' stroke-width='.8'/>")
        else:
            first, last = bisect.bisect_left(times,lo), bisect.bisect_right(times,hi)
            maximum = max(values[first:last], default=1) or 1
            points = " ".join(f"{x(times[i]):.1f},{145-values[i]/maximum*115:.1f}" for i in range(first,last))
            drawing.append(f"<polyline points='{points}' fill='none' stroke='#245c88'/>")
        for key,color in [("callback_host_s","#c43b3b"),("release_host_s","#853fa0"),("click_host_s","#158454"),("release_click_host_s","#158454")]:
            t = row.get(key)
            if t is not None and lo<=t<=hi:
                drawing.append(f"<line x1='{x(t):.1f}' x2='{x(t):.1f}' y1='15' y2='155' stroke='{color}' stroke-width='1.5'/>")
        for cue in (record or {}).get('cueMarkers') or []:
            t = cue['hostSeconds']
            if lo<=t<=hi:
                drawing.append(f"<line x1='{x(t):.1f}' x2='{x(t):.1f}' y1='15' y2='155' stroke='#999' stroke-dasharray='3 4'/><text x='{x(t)+3:.1f}' y='12'>{esc(cue['stage'])}</text>")
        origin=row['callback_host_s']
        drawing.append(f"<text x='30' y='177'>{(lo-origin)*1000:.0f} ms</text><text x='845' y='177'>{(hi-origin)*1000:.0f} ms</text>")
        return "<svg viewBox='0 0 960 190' role='img' aria-label='Waveform and input events'>"+"".join(drawing)+"</svg>"
    for row in rows:
        v = row['acoustic_proxy_ms']
        label = '—' if v is None else f'{v:.3f} ms'
        parts.append(f"<details><summary>Trial {row['trial']}: {esc(row['status'])} · {label} · {esc(row['reason'])}</summary><p>Sequence: {esc(row['sequence_status'])}; {esc(row['sequence_issues'])}. Hold: {esc(row['hold_ms'])} ms. Release sound: {esc(row['release_acoustic_status'])}.</p>")
        t = row['callback_host_s']
        if t is not None:
            end = (row['release_host_s'] or t)+.18
            if time_at: parts.append("<p>Raw waveform · complete press/release cycle (min/max samples preserved)</p>"+plot(row,t-.18,end,True))
            parts.append("<p>Press onset detail · derivative-RMS envelope</p>"+plot(row,t-PRE,t+POST))
        else: parts.append("<p>No press callback; attempt retained in the denominator.</p>")
        parts.append("</details>")
    return "\n".join(parts)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("exports", nargs="+", help="Run ZIP files or raw run directories")
    parser.add_argument("--out", default="results", help="Output directory")
    parser.add_argument("--compare", nargs=2, metavar=("BASELINE", "COMPARISON"), help="Exact condition labels; reports comparison minus baseline")
    parser.add_argument("--exclude", help="Optional CSV: run_id,trial,reason. Preserve written reasons for manual exclusions.")
    args = parser.parse_args()
    out = Path(args.out); out.mkdir(parents=True, exist_ok=True)
    exclusions, exclusion_audit = {}, []
    if args.exclude:
        with open(args.exclude, newline="") as handle:
            for row in csv.DictReader(handle):
                if not row.get("reason", "").strip():
                    parser.error("Every manual exclusion needs a reason")
                exclusions.setdefault(row["run_id"], set()).add(int(row["trial"]))
                exclusion_audit.append(row)
    runs, all_rows, seen = [], [], set()
    for path in args.exports:
        try:
            record, audio, hashes = load_run(path)
            if record["id"] in seen:
                raise ValueError("Duplicate run UUID in inputs")
            seen.add(record["id"])
            run, rows, env = analyze(record, audio, exclusions.get(record["id"], ()))
            invalid_trials = exclusions.get(record["id"], set()) - {r["trial"] for r in rows}
            if invalid_trials:
                raise ValueError(f"Exclusions refer to absent trials: {sorted(invalid_trials)}")
            run.update(source=str(Path(path).resolve()), **hashes)
            # Use generated filenames so metadata can never escape the output directory.
            review_name = f"review-{len(runs) + 1:03d}.html"
            (out / review_name).write_text(review_html(run, rows, env, record=record, audio=audio), encoding="utf-8")
            run["review_file"] = review_name
            runs.append(run); all_rows.extend(rows)
        except (ValueError, KeyError, OSError, zipfile.BadZipFile) as error:
            parser.error(f"{path}: {error}")
    if set(exclusions) - seen:
        parser.error("Exclusion CSV refers to a run absent from the input exports")
    comparison = None
    if args.compare:
        try:
            comparison = paired_comparison(runs, args.compare)
        except ValueError as error:
            comparison = {"error": str(error)}
    output = {"analyzer_version": VERSION, "measurement_status": "Uncalibrated acoustic proxy; manual waveform review required",
              "parameters": {"search_before_ms": PRE * 1000, "search_after_ms": POST * 1000,
                             "bin_ms": BIN_SECONDS * 1000, "merge_ms": MERGE_SECONDS * 1000,
                             "minimum_derivative_RMS": MIN_THRESHOLD, "seed_derivative_RMS": SEED_THRESHOLD,
                             "precursor_guard_ms": PRECURSOR_SECONDS * 1000, "default_MAD_multiplier": 6},
              "manual_exclusions": exclusion_audit, "runs": runs, "paired_comparison": comparison}
    (out / "summary.json").write_text(json.dumps(output, indent=2, allow_nan=False) + "\n")
    fields = ["run_id", "trial", "callback_host_s", "click_host_s", "acoustic_proxy_ms", "status", "reason", "release_host_s", "release_click_host_s", "release_proxy_ms",
              "release_acoustic_status", "hold_ms", "sequence_status", "sequence_issues"]
    with (out / "trials.csv").open("w", newline="") as handle:
        writer = csv.DictWriter(handle, fields); writer.writeheader(); writer.writerows(all_rows)
    lines = ["# Controller acoustic timing — provisional", "", "These values are callback minus microphone-transient timestamps. They are not absolute electrical input latency or a measurement of Bluetooth connection interval. Review the linked waveforms before using results.", "", "| Condition | Attempts | Matched | Median proxy (ms) | p95 proxy (ms) | QA eligible |", "|---|---:|---:|---:|---:|---|"]
    def number(v): return "—" if v is None else f"{v:.3f}"
    for r in runs:
        s = r.get("acoustic_proxy_ms", {})
        label = str(r['configuration']['condition']).replace('|', '\\|').replace('\n', ' ')
        lines.append(f"| [{label}]({r['review_file']}) | {r.get('attempted_trials', r['selected_presses'])} | {s.get('n', 0)} | {number(s.get('median_ms'))} | {number(s.get('p95_ms'))} | {'Yes, pending review' if r['comparison_eligible'] else 'No'} |")
    lines.extend(["", "Raw per-trial values and rejection reasons: [trials.csv](trials.csv). Full metadata, hashes and threshold sensitivity: [summary.json](summary.json).", "", "## Paired comparison", "", "```json", json.dumps(comparison, indent=2), "```", "", "## Run notes", ""])
    for r in runs:
        lines.append(f"- {r['run_id']}: " + "; ".join(r["warnings"] + ([r["audio_error"]] if "audio_error" in r else []) or ["Automatic QA passed; inspect waveforms."]))
    lines.extend(["", "A 95% bootstrap interval describes repeatability across these paired blocks. It excludes systematic reference bias and does not generalize to other controllers, firmware, phones, games or users. Matched-only quantiles can be biased by rejected trials and the finite matching window. No perceptibility conclusion follows from this measurement alone.", ""])
    (out / "REPORT.md").write_text("\n".join(lines), encoding="utf-8")
    print(f"Analyzed {len(runs)} runs. Read {out / 'REPORT.md'} and review waveforms before citing values.")
    if comparison and "error" in comparison:
        print("Comparison withheld: " + comparison["error"], file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
