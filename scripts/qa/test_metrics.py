import unittest
from metrics import compare, parse, startup_sample, summarize


class Gates(unittest.TestCase):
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
