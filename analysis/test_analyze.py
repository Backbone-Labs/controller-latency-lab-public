"""Synthetic signals validate software, not physical controller performance."""
import array
import copy
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import zipfile

import analyze as a


def synthetic(delay_ms=8, count=4):
    rate, start = 8000, 1000.0
    audio = array.array("f", [0.0]) * ((count + 2) * rate)
    events = []
    for i in range(count):
        offset = (i + 1) * rate
        audio[offset] = .3
        audio[offset + 1] = -.2
        callback = start + offset / rate + delay_ms / 1000
        events.append(dict(callbackHostSeconds=callback, frameworkEventTimestamp=callback - 900,
                           element="A", value=1, pressed=True, selectedPress=True))
        events.append(dict(callbackHostSeconds=callback + .4, frameworkEventTimestamp=callback - 900 + .4,
                           element="A", value=0, pressed=False, selectedPress=False))
        release = offset + int(.4 * rate)
        audio[release] = .2
    chunks = [dict(sampleOffset=i, frameCount=min(1024, len(audio) - i), hostSeconds=start + i / rate,
                   sampleTime=i, sampleRate=rate, arrivalHostSeconds=start + i / rate + .150)
              for i in range(0, len(audio), 1024)]
    config = dict(condition="wired", unitID="SYNTHETIC-1", firmware="fixture", button="A", microphone=True,
                  transport="Wired (operator declared)", gameMode="Off", pairID="1")
    metadata = {key: "fixture" for key in a.COMPATIBLE_META}
    return dict(schemaVersion=1, id="SYNTHETIC-RUN", configuration=config, metadata=metadata,
                audioChunks=chunks, events=events, warnings=[], stopReason="Target reached"), audio


class AcousticTests(unittest.TestCase):
    def test_recovery_ignores_audio_callback_delivery_delay(self):
        record, audio = synthetic(8)
        result, rows, _ = a.analyze(record, audio)
        self.assertEqual(len(rows), 4)
        self.assertEqual(result["acoustic_proxy_ms"]["n"], 4)
        self.assertAlmostEqual(result["acoustic_proxy_ms"]["median_ms"], 8, places=6)
        self.assertFalse(result["comparison_eligible"])  # small exploratory run

    def test_negative_measurements_are_retained(self):
        record, audio = synthetic(-4)
        result, rows, _ = a.analyze(record, audio)
        self.assertAlmostEqual(result["acoustic_proxy_ms"]["median_ms"], -4, places=6)
        self.assertTrue(all(r["status"] == "accepted" for r in rows))

    def test_audio_timestamp_gap_invalidates_run(self):
        record, audio = synthetic()
        record["audioChunks"][2]["hostSeconds"] += .01
        result, rows, _ = a.analyze(record, audio)
        self.assertIn("gap/overlap", result["audio_error"])
        self.assertFalse(rows)

    def test_missing_audio_host_timestamp_invalidates_run(self):
        record, audio = synthetic()
        record["audioChunks"][1]["hostSeconds"] = None
        result, _, _ = a.analyze(record, audio)
        self.assertIn("Invalid audio clock", result["audio_error"])

    def test_mismatched_raw_sample_count_invalidates_run(self):
        record, audio = synthetic()
        audio.pop()
        result, _, _ = a.analyze(record, audio)
        self.assertIn("count mismatch", result["audio_error"])

    def test_multiple_clicks_are_not_resolved_by_nearest_callback(self):
        record, audio = synthetic()
        audio[8000 + 400] = .3  # 50 ms after the real click
        _, rows, _ = a.analyze(record, audio)
        self.assertEqual(rows[0]["reason"], "multiple_transients")
        self.assertEqual(rows[1]["status"], "accepted")

    def test_early_release_rejected(self):
        record, audio = synthetic()
        record["events"][1]["callbackHostSeconds"] = record["events"][0]["callbackHostSeconds"] + .06
        _, rows, _ = a.analyze(record, audio)
        self.assertEqual(rows[0]["reason"], "release_inside_search_window")

    def test_exclusions_and_no_acoustic_match(self):
        record, audio = synthetic()
        _, rows, _ = a.analyze(record, audio, excluded={2})
        self.assertEqual(rows[1]["reason"], "operator_excluded")
        silent = array.array("f", [0.0]) * len(audio)
        result, rows, _ = a.analyze(record, silent)
        self.assertEqual(result["acoustic_proxy_ms"]["n"], 0)
        self.assertTrue(all(r["reason"] == "no_transient" for r in rows))

    def test_one_transient_cannot_explain_two_presses(self):
        record, audio = synthetic()
        event = dict(record["events"][0]); event["callbackHostSeconds"] += .030
        record["events"].append(event)
        _, rows, _ = a.analyze(record, audio)
        self.assertEqual(rows[0]["reason"], "transient_shared_by_multiple_presses")
        self.assertEqual(rows[-1]["reason"], "transient_shared_by_multiple_presses")

    def test_full_cli_exports_audit_report_from_zip(self):
        record, audio = synthetic()
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary); source = root / "fixture.zip"
            with zipfile.ZipFile(source, "w") as archive:
                archive.writestr("run.json", json.dumps(record))
                archive.writestr("audio.f32le", audio.tobytes())
            out = root / "report"
            subprocess.run([sys.executable, str(Path(a.__file__)), str(source), "--out", str(out)], check=True, capture_output=True)
            report = json.loads((out / "summary.json").read_text())
            self.assertAlmostEqual(report["runs"][0]["acoustic_proxy_ms"]["median_ms"], 8)
            self.assertEqual(len((out / "trials.csv").read_text().splitlines()), 5)
            self.assertIn("Trial 4", (out / "review-001.html").read_text())
            self.assertEqual(len(report["runs"][0]["audio_sha256"]), 64)


class ComparisonTests(unittest.TestCase):
    def make_runs(self, pairs=5):
        record, audio = synthetic(4, count=30)
        run, _, _ = a.analyze(record, audio)
        self.assertTrue(run["comparison_eligible"])
        runs = []
        for i in range(pairs):
            for label, value in [("wired", 4), ("Bluetooth", 4 + i + 2)]:
                new = copy.deepcopy(run)
                new["configuration"].update(condition=label, pairID=str(i))
                new["acoustic_proxy_ms"]["median_ms"] = value
                runs.append(new)
        return runs

    def test_block_bootstrap_is_reproducible(self):
        runs = self.make_runs()
        result = a.paired_comparison(runs, ["wired", "Bluetooth"])
        self.assertEqual(result["mean_paired_difference_ms"], 4)
        self.assertEqual(len(result["complete_blocks"]), 5)
        self.assertEqual(result, a.paired_comparison(runs, ["wired", "Bluetooth"]))
        self.assertLess(result["bootstrap_95_interval_ms"][0], 4)
        self.assertGreater(result["bootstrap_95_interval_ms"][1], 4)

    def test_insufficient_pairs_do_not_produce_interval(self):
        result = a.paired_comparison(self.make_runs(2), ["wired", "Bluetooth"])
        self.assertIsNone(result["bootstrap_95_interval_ms"])

    def test_cross_controller_comparison_is_refused(self):
        runs = self.make_runs()
        runs[1]["configuration"]["unitID"] = "different"
        with self.assertRaisesRegex(ValueError, "Incompatible unitID"):
            a.paired_comparison(runs, ["wired", "Bluetooth"])

    def test_duplicate_pair_and_unknown_firmware_are_refused(self):
        runs = self.make_runs()
        with self.assertRaisesRegex(ValueError, "distinct condition"):
            a.paired_comparison(runs, ["wired", "wired"])
        with self.assertRaisesRegex(ValueError, "Duplicate condition"):
            a.paired_comparison(runs + [runs[0]], ["wired", "Bluetooth"])
        runs[0]["configuration"]["firmware"] = "Unknown"
        with self.assertRaisesRegex(ValueError, "Missing/unknown"):
            a.paired_comparison(runs, ["wired", "Bluetooth"])


if __name__ == "__main__":
    unittest.main()
