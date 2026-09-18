import copy
import unittest
import analyze as a
from test_analyze import synthetic

class RobustTests(unittest.TestCase):
    def test_close_precursor_is_ambiguous_not_reported_as_slow_input(self):
        record, audio = synthetic()
        audio[8000 - 80] = .0008  # Weak precursor 10 ms before the substantial click.
        _, rows, _ = a.analyze(record, audio)
        self.assertEqual(rows[0]['reason'], 'ambiguous_onset')

    def test_two_strong_bursts_inside_old_merge_interval_are_rejected(self):
        record, audio = synthetic()
        audio[8000 + 64] = .2  # Two distinct bursts, 8 ms apart.
        _, rows, _ = a.analyze(record, audio)
        self.assertEqual(rows[0]['reason'], 'multiple_transients')

    def test_delay_injection_preserves_sound_identity(self):
        record, audio = synthetic()
        base, before, _ = a.analyze(record, audio)
        for e in record['events']:
            e['callbackHostSeconds'] += .0075
        result, after, _ = a.analyze(record, audio)
        self.assertEqual([r['click_host_s'] for r in before], [r['click_host_s'] for r in after])
        self.assertAlmostEqual(result['acoustic_proxy_ms']['median_ms'] - base['acoustic_proxy_ms']['median_ms'], 7.5, places=6)

    def test_missing_release_is_rejected(self):
        record, audio = synthetic()
        record['events'] = record['events'][:-1]
        _, rows, _ = a.analyze(record, audio)
        self.assertEqual(rows[-1]['reason'], 'missing_release_event')

    def test_guided_timeout_is_in_acceptance_denominator(self):
        record, audio = synthetic(count=1)
        down, up = record['events']
        record['guidedTrials'] = [
            dict(number=1, cueHostSeconds=1000.5, pressHostSeconds=down['callbackHostSeconds'],
                 releaseCueHostSeconds=1001.3, releaseHostSeconds=up['callbackHostSeconds'], endHostSeconds=1001.5, issues=[]),
            dict(number=2, cueHostSeconds=1002, endHostSeconds=1010, issues=['press_timeout'])]
        result, rows, _ = a.analyze(record, audio)
        self.assertEqual(result['attempted_trials'], 2)
        self.assertEqual(result['sequence_valid_trials'], 1)
        self.assertEqual(result['acceptance_fraction'], .5)
        self.assertEqual(rows[-1]['reason'], 'press_timeout')

    def test_guided_early_release_is_independently_checked(self):
        record, audio = synthetic(count=1)
        down, up = record['events']
        record['guidedTrials'] = [dict(number=1, cueHostSeconds=1000.5,
            pressHostSeconds=down['callbackHostSeconds'], releaseCueHostSeconds=1001.6,
            releaseHostSeconds=up['callbackHostSeconds'], endHostSeconds=1001.7, issues=[])]
        _, rows, _ = a.analyze(record, audio)
        self.assertEqual(rows[0]['sequence_status'], 'invalid')
        self.assertEqual(rows[0]['reason'], 'early_release')

    def test_threshold_sensitivity_changes_actual_thresholds(self):
        record, audio = synthetic()
        result, _, _ = a.analyze(record, audio)
        thresholds = {r['threshold'] for r in result['threshold_sensitivity_MAD'].values()}
        self.assertEqual(len(thresholds), 3)

    def test_noisy_preparation_cannot_pass_qa(self):
        record, audio = synthetic(count=30)
        record['armHostSeconds'] = 1000.9
        for i in range(1200, 7200): audio[i] = .01 if i % 2 else -.01
        result, _, _ = a.analyze(record, audio)
        self.assertTrue(any('Preparation' in w for w in result['warnings']))
        self.assertFalse(result['comparison_eligible'])

    def test_review_includes_raw_waveform_and_release(self):
        record, audio = synthetic(count=1)
        run, rows, env = a.analyze(record, audio)
        document = a.review_html(run, rows, env, record=record, audio=audio)
        self.assertIn('Raw waveform', document)
        self.assertIn('Release callback', document)

if __name__ == '__main__': unittest.main()
