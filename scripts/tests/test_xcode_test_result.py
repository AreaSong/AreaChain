from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from xcode_test_result import verified_counts


def summary():
    counts = {"passedTests": 2, "failedTests": 0, "skippedTests": 0, "expectedFailures": 0}
    return {**counts, "result": "Passed", "totalTestCount": 2, "devicesAndConfigurations": [
        {**counts, "passedTests": 6, "skippedTests": 1},
        {**counts, "passedTests": 4},
    ]}


class XcodeTestResultTests(unittest.TestCase):
    def test_parameterized_instances_and_mixed_skips_are_reported_separately(self):
        methods, counts = verified_counts(summary())
        self.assertEqual(methods, 2)
        self.assertEqual(counts, {"passedTests": 10, "failedTests": 0, "skippedTests": 1, "expectedFailures": 0})

    def test_expected_failure_must_be_backed_by_matching_execution(self):
        counts = {"passedTests": 0, "failedTests": 0, "skippedTests": 0, "expectedFailures": 1}
        report = {**counts, "result": "Expected Failure", "totalTestCount": 1, "devicesAndConfigurations": [dict(counts)]}
        self.assertEqual(verified_counts(report), (1, counts))
        report["expectedFailures"] = 0
        with self.assertRaises(ValueError):
            verified_counts(report)

    def test_required_counts_and_execution_are_checked_in_both_layers(self):
        changes = [("passedTests", None), ("skippedTests", True), ("expectedFailures", "0"), ("failedTests", -1),
                   ("failedTests", 1), ("passedTests", 0)]
        for top in [True, False]:
            for key, value in changes:
                with self.subTest(top=top, key=key, value=value):
                    report = summary()
                    if not top:
                        report["devicesAndConfigurations"] = report["devicesAndConfigurations"][:1]
                    target = report if top else report["devicesAndConfigurations"][0]
                    if value is None:
                        del target[key]
                    else:
                        target[key] = value
                    with self.assertRaises(ValueError):
                        verified_counts(report)

    def test_incomplete_summary_or_non_success_terminal_cannot_pass(self):
        cases = [{"result": "unknown", "totalTestCount": 0, "devicesAndConfigurations": []},
                 {**summary(), "totalTestCount": 0}, {**summary(), "totalTestCount": True},
                 {**summary(), "devicesAndConfigurations": []}, {**summary(), "devicesAndConfigurations": [None]},
                 {**summary(), "result": "Failed"}, {**summary(), "result": "Skipped"}, None]
        for case in cases:
            with self.subTest(case=case):
                with self.assertRaises(ValueError):
                    verified_counts(case)
