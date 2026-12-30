import unittest
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
from interactive import CHECKS, decision
from metrics import compare, parse, startup_sample, summarize


class Gates(unittest.TestCase):
    def test_github_delta_names_and_incomplete_distribution(self):
        stage = run_path(str(Path(__file__).resolve().parents[1] / 'updates/stage-github-deltas.py'))['stage']
        with TemporaryDirectory() as scratch:
            work = Path(scratch)
            dist = work / 'dist'
            dist.mkdir()
            feed = work / 'appcast.xml'
            feed.write_text('<rss xmlns:sparkle="urn:sparkle"><sparkle:deltas>'
                            '<enclosure url="https://example.org/new/A%20B.delta" length="3"/>'
                            '<enclosure url="https://example.org/old/A%20B.delta" length="2"/>'
                            '</sparkle:deltas></rss>')
            with self.assertRaises(FileNotFoundError):
                stage(work, dist, 'https://example.org/new/')
            (work / 'A B.delta').write_bytes(b'abc')
            stage(work, dist, 'https://example.org/new/')
            self.assertIn('new/A.B.delta', feed.read_text())
            self.assertIn('old/A%20B.delta', feed.read_text())
            self.assertEqual((dist / 'A.B.delta').read_bytes(), b'abc')
            with self.assertRaises(ValueError):
                stage(work, dist, 'https://example.org/new/')

    def test_interactive_release_attestation(self):
        report = dict(commit='abc', dirty=False)
        complete = dict.fromkeys(CHECKS, 'PASS') | dict(commit='abc')
        self.assertEqual(decision(report, complete, {}), 'PASS')
        for change in (dict(commit='other'), dict(finder_drag='FAIL'), dict(voiceover=None)):
            self.assertEqual(decision(report, complete | change, {}), 'BLOCKED')

    def test_waiver_is_scoped_to_beta_three(self):
        report = dict(commit='abc', dirty=False)
        evidence = dict.fromkeys(CHECKS, 'NOT_OBSERVED') | dict(commit='abc', exception='maintainer-approved-beta.3')
        env = dict(GITHUB_EVENT_NAME='workflow_dispatch', GITHUB_SHA='abc', APP_VERSION='3.0.0-beta.3',
                   GITHUB_REPOSITORY='gobelet69/iridecence-pdf-reader', GITHUB_REF='refs/tags/v3.0.0-beta.3',
                   REQUIRE_SPARKLE_PUBLIC_KEY='1')
        self.assertEqual(decision(report, evidence, env), 'WAIVED')
        for key in env:
            self.assertEqual(decision(report, evidence, env | {key: 'other'}), 'BLOCKED')
        for key in evidence:
            self.assertEqual(decision(report, evidence | {key: 'FAIL'}, env), 'BLOCKED')
        self.assertEqual(decision(report | dict(dirty=True), evidence, env), 'BLOCKED')
        self.assertEqual(decision(report, {}, env), 'BLOCKED')

    def test_slowdown_is_a_failure_even_with_outlier(self):
        self.assertEqual(compare('open_ms', [100, 101, 600], [201, 202, 200])['status'], 'FAIL')
        self.assertEqual(compare('open_ms', [100, 101, 600], [100, 101, 99])['status'], 'WARN')

    def test_reference_variation_is_reported_even_when_candidate_improves(self):
        item = compare('open_ms', [100, 101, 600, 102], [88, 93, 94, 97])
        self.assertEqual(item['status'], 'WARN')
        self.assertEqual(item['reasons'], ['baseline_spread'])
        self.assertLess(item['delta'], 0)
        self.assertEqual(compare('open_ms', [100] * 4, [150] * 4)['reasons'], ['over_budget'])

    def test_memory_growth_is_a_failure(self):
        self.assertEqual(compare('peak_rss', [60_000_000] * 3, [100_000_000] * 3)['status'], 'FAIL')

    def test_missing_stage_or_nonfinite_value_fails(self):
        for result in ('', 'cold_build nan 1 1 1 1', 'cold_build 10 1 1 1 1'):
            with self.assertRaises(ValueError):
                parse('index', result)

    def test_startup_timing_includes_appkit(self):
        sample = 'home_ready 300 1 1 1 1\nappkit_start 230 1 1 1 1\nreader_setup 70 1 1 1 1\n'
        self.assertEqual(startup_sample(sample)['home_ready'], 300)
        for invalid in (sample * 2, sample.replace('300', '70'), sample.replace('230', 'nan'), ''):
            with self.assertRaises(ValueError):
                startup_sample(invalid)

    def test_sample_size(self):
        self.assertNotIn('p95', summarize([1, 2, 3]))
        self.assertEqual(summarize(list(range(1, 21)))['p95'], 19)


if __name__ == '__main__':
    unittest.main()
