"""探索监督器只管理自建合成子进程；不打开应用或用户资料库。"""

import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import quality_gate as quality
import storage_experiment_gate as experiment


class StorageExperimentGateTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="areachain-experiment-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def frames(self, pid=123, engine="grdb", scale=10):
        evidence = {"engine": engine, "requested": scale, "completed": scale, "tasks": (scale + 1) // 2,
                    "documents": scale, "records": scale // 2, "occurrences": (scale + 1) // 2,
                    "blocks": 6 * scale, "tables": scale, "cells": 4 * scale, "references": 2 * scale,
                    "seedAPICalls": scale + (scale + 1) // 2, "payloadBytes": 100, "status": "running", "requestedJournal": "wal", "actualJournal": "wal",
                    "requestedBuild": "debug", "actualBuild": "debug", "corpusStrategy": "indexRegeneratedTwoPassV1",
                    "generated": scale, "generatedFingerprint": "a" * 64, "seededFingerprint": "a" * 64,
                    "seededPayloadBytes": 100, "runtime": {"observation": "independentReadOnlyGRDBConnection" if engine == "grdb" else "CoreDataInternalEngineUnknown"}}
        evidence["requestedBusyMilliseconds"] = 3000
        evidence["writerSettingsApplicability"] = "observed" if engine == "grdb" else "notApplicable"
        settings = {"busyMilliseconds": 3000, "journal": "wal", "synchronous": 2, "foreignKeys": True,
                    "observation": "ownedQueueReadOnlyValueSnapshot"}
        evidence["actualWriterSettings"] = dict(settings) if engine == "grdb" else None
        evidence["secondWriterSettings"] = dict(settings) if engine == "grdb" else None
        frames = [{"event": "operationFinished", "pid": pid,
                   "experiment": dict(evidence, phase=phase, seconds=[0.1] * experiment.PHASE_SAMPLES[phase])} for phase in experiment.PHASES]
        frames.append({"event": "experimentResult", "pid": pid,
                       "experiment": dict(evidence, phase="complete", status="passed")})
        return frames

    def write_frames(self, frames):
        path = self.root / "events.jsonl"
        path.write_text("".join(json.dumps(frame) + "\n" for frame in frames))
        return path

    def test_real_timeout_preserves_output_and_reaps_only_spawned_child(self):
        output, errors = self.root / "output.jsonl", self.root / "errors.log"
        command = [sys.executable, "-u", "-c", "import os,json,time; print(json.dumps({'pid':os.getpid(),'event':'started'}),flush=True); time.sleep(60)"]
        result = experiment.invoke(command, {}, output, errors, timeout=0.2)
        self.assertTrue(result["timedOut"])
        self.assertEqual(result["exitCode"], -9)
        self.assertEqual(json.loads(output.read_text())["pid"], result["pid"])
        with self.assertRaises(ProcessLookupError):
            os.kill(result["pid"], 0)

    def test_structured_input_is_not_shell_text(self):
        output, errors = self.root / "output", self.root / "errors"
        request = {"literal": "$(not-a-command) `data`\n中文"}
        result = experiment.invoke([sys.executable, "-u", "-c", "import sys; sys.stdout.write(sys.stdin.readline())"],
                                   request, output, errors, timeout=2)
        self.assertEqual(result["exitCode"], 0)
        self.assertEqual(json.loads(output.read_text()), request)

    def test_only_valid_complete_terminal_with_all_raw_samples_passes(self):
        path = self.write_frames(self.frames())
        status, _ = experiment.assess(path, {"pid": 123, "exitCode": 0, "timedOut": False}, "grdb", 10)
        self.assertEqual(status, "passed")
        for frames in (self.frames()[:-1], self.frames(pid=999), self.frames(scale=9)):
            with self.subTest(frames=frames):
                with self.assertRaises(ValueError):
                    experiment.assess(self.write_frames(frames), {"pid": 123, "exitCode": 0, "timedOut": False}, "grdb", 10)

    def test_soft_limit_and_partial_timeout_are_not_complete(self):
        frames = self.frames()
        frames[-1]["experiment"].update(status="limited", limitReason="elapsed180sSoft", completed=3)
        self.assertEqual(experiment.assess(self.write_frames(frames), {"pid": 123, "exitCode": 0, "timedOut": False}, "grdb", 10)[0], "warning")
        path = self.write_frames(frames[:1])
        with path.open("ab") as stream:
            stream.write(b'{"partial"')
        status, evidence = experiment.assess(path, {"pid": 123, "exitCode": -9, "timedOut": True}, "grdb", 10)
        self.assertEqual(status, "warning")
        self.assertTrue(evidence["trailingPartialLine"])

    def test_opt_in_plan_is_explicit_package_only_and_rejects_app_or_skipping_functional_checks(self):
        with patch.object(quality, "changed_files", return_value=[]), \
                patch.object(quality, "run_swift_build") as app:
            report = quality.run_profile(self.root, "swift", plan_only=True, storage_scale=10)
            self.assertEqual(report["status"], "passed")
            self.assertIn("storage-experiment-plan", [c["name"] for c in report["checks"]])
            self.assertIn("package-test-plan", [c["name"] for c in report["checks"]])
            app.assert_not_called()
            for options in ({"build_only": True}, {"only_testing": ["AreaChainTests/Test"]}):
                self.assertEqual(quality.run_profile(self.root, "swift", storage_scale=10, **options)["status"], "failed")
        with patch.object(quality, "changed_files", return_value=["AreaChain/App/App.swift"]), \
                patch.object(quality, "run_swift_build") as app:
            self.assertEqual(quality.run_profile(self.root, "swift", storage_scale=10)["status"], "failed")
            app.assert_not_called()

    def test_nonfinite_or_missing_measurements_cannot_be_complete(self):
        for invalid in ([float("nan")] * 5, [-1] * 5, [0.1] * 4):
            frames = self.frames(); frames[0]["experiment"]["seconds"] = invalid
            with self.subTest(values=invalid), self.assertRaises(ValueError):
                experiment.assess(self.write_frames(frames), {"pid": 123, "exitCode": 0, "timedOut": False}, "grdb", 10)

    def test_temporary_root_is_removed_only_after_invocation_returns(self):
        binary = self.root / "probe"
        binary.write_text("synthetic")
        roots = []
        def invoked(command, request, output, errors):
            root = Path(request["root"]); self.assertTrue(root.is_dir()); roots.append(root)
            output.write_text("".join(json.dumps(frame) + "\n" for frame in self.frames(engine=request["experiment"]["engine"])))
            errors.write_text("")
            return {"pid": 123, "exitCode": 0, "timedOut": False}
        with patch.object(experiment, "invoke", side_effect=invoked):
            result = experiment.run(self.root, binary, 10, "source", quality.gate)
        self.assertEqual(result["status"], "passed")
        self.assertTrue(all(not root.exists() for root in roots))
        self.assertTrue(all(item["temporaryRootRemovedAfterReap"] for item in result["experiment"]["runs"]))

    def test_stream_keeps_front_errors_and_requires_complete_tail(self):
        frames = self.frames()
        invalid = dict(frames[0], pid=999)
        with self.assertRaises(ValueError):
            experiment.assess(self.write_frames([invalid] + frames * 200), {"pid": 123, "exitCode": 0, "timedOut": False}, "grdb", 10)
        path = self.write_frames(frames)
        path.write_bytes(path.read_bytes().rstrip(b"\n"))
        with self.assertRaises(ValueError):
            experiment.assess(path, {"pid": 123, "exitCode": 0, "timedOut": False}, "grdb", 10)
        early = self.frames()[0]; early["experiment"]["seconds"] = [float("nan")]
        with self.assertRaises(ValueError):
            experiment.assess(self.write_frames([early] + self.frames()), {"pid": 123, "exitCode": 0, "timedOut": False}, "grdb", 10)

    def test_stream_does_not_load_whole_file_and_rejects_overlong_event(self):
        frames = self.frames()
        path = self.write_frames(frames[:-1] * 1000 + frames[-1:])
        with patch.object(Path, "read_bytes", side_effect=AssertionError("whole-file read")):
            self.assertEqual(experiment.assess(path, {"pid": 123, "exitCode": 0, "timedOut": False}, "grdb", 10)[0], "passed")
        path.write_bytes(b"x" * (experiment.MAX_EVENT_BYTES + 1))
        with self.assertRaises(ValueError):
            experiment.assess(path, {"pid": 123, "exitCode": 0, "timedOut": False}, "grdb", 10)

    def test_configuration_and_engine_journal_combinations_are_explicit(self):
        for scale, engine, journal in ((10, "unknown", "wal"), (10, "grdb", "unknown"),
                                       (10000, "all", "wal"), (10, "coreData", "delete"), (10, "all", "delete")):
            with self.subTest(scale=scale, engine=engine, journal=journal):
                self.assertIsNotNone(experiment.validate_options(scale, engine, journal))
        self.assertIsNone(experiment.validate_options(100000, "grdb", "delete"))
        request = experiment.request_for("grdb", 10000, self.root, "delete", "release")
        self.assertEqual(request["experiment"], {"engine": "grdb", "scale": 10000, "samples": 5, "seed": 7341,
                                                 "journal": "delete", "build": "release"})
        for key in ("actualBuild", "requestedBuild", "actualJournal", "requestedJournal"):
            frames = self.frames(); frames[0]["experiment"][key] = "unexpected"
            with self.subTest(key=key), self.assertRaises(ValueError):
                experiment.assess(self.write_frames(frames), {"pid": 123, "exitCode": 0, "timedOut": False}, "grdb", 10)

    def test_release_plan_is_package_only_and_invalid_options_do_not_start_work(self):
        with patch.object(quality, "changed_files", return_value=[]), patch.object(quality, "run_swift_build") as app:
            report = quality.run_profile(self.root, "swift", plan_only=True, package_configuration="release")
            self.assertIn("package-test-plan", [c["name"] for c in report["checks"]]); app.assert_not_called()
            report = quality.run_profile(self.root, "swift", storage_scale=100000, storage_engine="coreData")
            self.assertEqual(report["status"], "failed"); app.assert_not_called()
            self.assertEqual(quality.run_profile(self.root, "swift", storage_engine="grdb")["status"], "failed")


    def test_selected_release_delete_engine_is_not_silently_replaced(self):
        binary = self.root / "probe"; binary.write_text("synthetic")
        requests = []
        def invoked(command, request, output, errors):
            requests.append(request)
            frames = self.frames(engine="grdb")
            for frame in frames:
                frame["experiment"].update(requestedJournal="delete", actualJournal="delete", requestedBuild="release", actualBuild="release")
                frame["experiment"]["actualWriterSettings"]["journal"] = "delete"
                frame["experiment"]["secondWriterSettings"]["journal"] = "delete"
            output.write_text("".join(json.dumps(frame) + "\n" for frame in frames)); errors.write_text("")
            return {"pid": 123, "exitCode": 0, "timedOut": False}
        with patch.object(experiment, "invoke", side_effect=invoked), patch.object(experiment, "observation", return_value={"unavailable": "synthetic"}):
            result = experiment.run(self.root, binary, 10, "source", quality.gate, configuration="release", engine="grdb", journal="delete")
        self.assertEqual(result["status"], "passed"); self.assertEqual(len(requests), 1)
        self.assertEqual(requests[0]["experiment"]["build"], "release")
        self.assertEqual(requests[0]["experiment"]["journal"], "delete")
        self.assertEqual(result["experiment"]["configuration"], "release")
        with patch.object(experiment, "invoke") as invoke:
            self.assertEqual(experiment.run(self.root, binary, 10, "source", quality.gate, engine="coreData", journal="delete")["status"], "failed")
            invoke.assert_not_called()


    def test_mixed_selects_only_a_real_grdb_wal_session_and_binds_its_request(self):
        for scale, engine, journal in ((10, "grdb", "wal"), (100, "all", "wal"), (100, "coreData", "wal"), (100, "grdb", "delete")):
            self.assertIsNotNone(experiment.validate_options(scale, engine, journal, "workspaceMixed"))
        self.assertIsNone(experiment.validate_options(100, "grdb", "wal", "workspaceMixed"))
        request = experiment.request_for("grdb", 100, self.root, scenario="workspaceMixed")
        self.assertEqual(request["experiment"]["scenario"], "workspaceMixed")
        with patch.object(quality, "changed_files", return_value=[]):
            report = quality.run_profile(self.root, "swift", plan_only=True, storage_scale=100,
                                         storage_engine="grdb", storage_scenario="workspaceMixed")
        self.assertEqual(report["status"], "passed")
        self.assertIn("workspaceMixed", report["checks"][-1]["detail"])

    def test_mixed_limit_reports_verified_progress_and_phases_that_did_not_run(self):
        frames = self.frames()
        constructor = next(f for f in frames if f["experiment"]["phase"] == "initialConstructorNewStore")
        constructor["event"] = "operationStarted"
        constructor["experiment"]["seconds"] = []
        import copy
        start = copy.deepcopy(constructor)
        start["event"] = "operationStarted"
        start["experiment"].update(phase="mixedGenerateAndEncodeInput", seconds=[])
        for evidence in (start["experiment"], constructor["experiment"]):
            evidence.update(requested=100, scenario="workspaceMixed", completed=0)
        finished = copy.deepcopy(start)
        finished["event"] = "operationFinished"
        finished["experiment"].update(seconds=[0.1], userCPUSeconds=0.08, systemCPUSeconds=0.01,
                                       peakResidentBytes=1024, diskBytes=0, databaseBytes=0, walBytes=0, resourceBytes=0)
        finish_constructor = copy.deepcopy(finished)
        finish_constructor["experiment"]["phase"] = "initialConstructorNewStore"
        seed = copy.deepcopy(constructor)
        seed["event"] = "operationStarted"
        seed["experiment"].update(phase="mixedSeedViaRealPorts", completed=0, seconds=[])
        progress = copy.deepcopy(seed)
        progress["event"] = "seedProgress"
        progress["experiment"]["completed"] = 79
        invocation = {"pid": 123, "exitCode": -9, "timedOut": True}
        status, evidence = experiment.assess(self.write_frames([start, finished, constructor, finish_constructor, seed, progress]),
                                             invocation, "grdb", 100, scenario="workspaceMixed")
        self.assertEqual(status, "warning")
        self.assertEqual(evidence["lastEvent"]["experiment"]["completed"], 79)
        self.assertEqual(evidence["startedWithoutCompletion"], ["mixedSeedViaRealPorts"])
        self.assertIn("mixedRecordEdit", evidence["notReached"])
        self.assertNotIn("mixedGenerateAndEncodeInput", evidence["notReached"])
        with self.assertRaises(ValueError):
            experiment.assess(self.write_frames([constructor, start]), invocation, "grdb", 100, scenario="workspaceMixed")
        with self.assertRaises(ValueError):
            experiment.assess(self.write_frames([start, constructor, finished]), invocation, "grdb", 100, scenario="workspaceMixed")

    def test_mixed_terminal_cannot_claim_complete_beyond_the_search_budget(self):
        samples = {phase: [0.1] for phase in experiment.MIXED_PHASES}
        result = {"phase": "complete", "completed": 100_000, "documents": 80_000,
                  "tasks": 40_000, "records": 40_000, "occurrences": 40_000, "resources": 8_000,
                  "bookmarks": 4_000, "collections": 4_000, "tags": 4_000, "recycled": 6_000,
                  "documentVersions": 80_001, "resourceVersions": 8_000, "seedAPICalls": 115_000,
                  "requests": 107_002, "effects": 107_001, "resourceBytes": 24_640,
                  "seedAssetStageSeconds": 1.0, "seedCommitSeconds": 1.0,
                  "searchCoverage": "complete", "searchScannedObjects": 10_000}
        with self.assertRaisesRegex(ValueError, "搜索完整性"):
            experiment.validate_mixed_terminal(result, samples, 100_000)
        result["searchCoverage"] = "partial"
        experiment.validate_mixed_terminal(result, samples, 100_000, search_complete=False)
        result["searchScannedObjects"] = 9_999
        with self.assertRaisesRegex(ValueError, "搜索覆盖"):
            experiment.validate_mixed_terminal(result, samples, 100_000, search_complete=False)

    def test_two_pass_or_incomplete_counts_cannot_be_reported_complete(self):
        for key, value in (("generated", 9), ("completed", 9), ("seededPayloadBytes", 99),
                           ("seededFingerprint", "b" * 64), ("generatedFingerprint", ""),
                           ("corpusStrategy", "other")):
            frames = self.frames(); frames[-1]["experiment"][key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                experiment.assess(self.write_frames(frames), {"pid": 123, "exitCode": 0, "timedOut": False}, "grdb", 10)
        frames = self.frames(); frames[-1]["experiment"].update(status="limited", limitReason="diskBudget", completed=9)
        self.assertEqual(experiment.assess(self.write_frames(frames), {"pid": 123, "exitCode": 0, "timedOut": False}, "grdb", 10)[0], "warning")


    def test_failed_terminal_keeps_verified_identity_phase_samples_and_never_completes(self):
        frames = self.frames()
        position = next(i for i, f in enumerate(frames) if f["experiment"]["phase"] == "twoWriterCASIncludingVerification")
        failed = json.loads(json.dumps(frames[position]))
        failed.update(event="experimentResult")
        failed["experiment"].update(status="failed", failureCategory="casBusy", seconds=[])
        frames = frames[:position] + [failed]
        invocation = {"pid": 123, "exitCode": 2, "timedOut": False}
        status, evidence = experiment.assess(self.write_frames(frames), invocation, "grdb", 10)
        self.assertEqual(status, "failed"); self.assertEqual(evidence["outcome"], "experimentFailure")
        self.assertEqual(evidence["result"]["failureCategory"], "casBusy")
        self.assertNotIn("reopenConstructorOnlyOSCacheRetained", evidence["samples"])
        for category in ("", "private/error", "unexpectedIdentifier"):
            malformed = json.loads(json.dumps(frames)); malformed[-1]["experiment"]["failureCategory"] = category
            with self.subTest(category=category), self.assertRaises(ValueError):
                experiment.assess(self.write_frames(malformed), invocation, "grdb", 10)
        for invalid in (dict(invocation, pid=999), dict(invocation, exitCode=0)):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                experiment.assess(self.write_frames(frames), invalid, "grdb", 10)
        with self.assertRaises(ValueError):
            experiment.assess(self.write_frames(frames + self.frames()[-1:]), invocation, "grdb", 10)
        self.assertEqual(experiment.assess(self.write_frames(frames), dict(invocation, exitCode=-9, timedOut=True), "grdb", 10)[0], "failed")

    def test_requested_and_both_actual_busy_settings_must_match_for_complete(self):
        for field in ("requestedBusyMilliseconds", "actualWriterSettings", "secondWriterSettings"):
            frames = self.frames()
            terminal = json.loads(json.dumps(frames[-1])); frames[-1] = terminal
            if field == "requestedBusyMilliseconds": terminal["experiment"][field] = 200
            else: terminal["experiment"][field]["busyMilliseconds"] = 200
            with self.subTest(field=field), self.assertRaises(ValueError):
                experiment.assess(self.write_frames(frames), {"pid": 123, "exitCode": 0, "timedOut": False}, "grdb", 10)
        terminal["experiment"].update(status="failed", failureCategory="writerSettingsMismatch")
        status, evidence = experiment.assess(self.write_frames(frames), {"pid": 123, "exitCode": 2, "timedOut": False}, "grdb", 10)
        self.assertEqual(status, "failed"); self.assertEqual(evidence["result"]["secondWriterSettings"]["busyMilliseconds"], 200)

    def test_core_data_settings_are_not_applicable_and_grdb_pending_is_only_early(self):
        frames = self.frames(engine="coreData")
        self.assertEqual(experiment.assess(self.write_frames(frames), {"pid": 123, "exitCode": 0, "timedOut": False}, "coreData", 10)[0], "passed")
        frames[-1]["experiment"]["writerSettingsApplicability"] = "observed"
        with self.assertRaises(ValueError):
            experiment.assess(self.write_frames(frames), {"pid": 123, "exitCode": 0, "timedOut": False}, "coreData", 10)
        frames = self.frames(); early = json.loads(json.dumps(frames[0]))
        early.update(event="experimentStarted")
        early["experiment"].update(phase="generateAndEncodeInput", completed=0, writerSettingsApplicability="pending",
                                     actualWriterSettings=None, secondWriterSettings=None, actualJournal=None)
        self.assertEqual(experiment.assess(self.write_frames([early] + frames), {"pid": 123, "exitCode": 0, "timedOut": False}, "grdb", 10)[0], "passed")
        early["experiment"]["phase"] = "warmTaskDefinitionRead"
        with self.assertRaises(ValueError):
            experiment.assess(self.write_frames([early] + frames), {"pid": 123, "exitCode": 0, "timedOut": False}, "grdb", 10)


    def test_failed_assessment_cannot_be_masked_by_a_later_successful_engine(self):
        binary = self.root / "probe"; binary.write_text("synthetic")
        def invoked(command, request, output, errors):
            engine = request["experiment"]["engine"]; frames = self.frames(engine=engine)
            if engine == "grdb":
                frames[-1]["experiment"].update(status="failed", phase="twoWriterCASIncludingVerification", failureCategory="casBusy")
            output.write_text("".join(json.dumps(frame) + "\n" for frame in frames)); errors.write_text("")
            return {"pid": 123, "exitCode": 2 if engine == "grdb" else 0, "timedOut": False}
        with patch.object(experiment, "invoke", side_effect=invoked), patch.object(experiment, "observation", return_value={}):
            result = experiment.run(self.root, binary, 10, "source", quality.gate)
        self.assertEqual([r["status"] for r in result["experiment"]["runs"]], ["failed", "passed"])
        self.assertEqual(result["status"], "failed")



if __name__ == "__main__":
    unittest.main()
