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
                    "seedAPICalls": scale + (scale + 1) // 2, "payloadBytes": 100, "status": "running"}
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


if __name__ == "__main__":
    unittest.main()
