"""包门禁的反例与接线；临时目录和模拟命令不启动原生应用。"""

from contextlib import contextmanager
import fcntl
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import quality_gate as quality
import swift_package_gate as package
import swift_test_scope as scope


class SwiftPackageGateTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="areachain-package-gate-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.source = self.write(package.PACKAGE + "/Sources/CoreContracts/Identity.swift", "struct Identity {}\n")
        self.write(package.PACKAGE + "/Package.swift", "// swift-tools-version: 6.0\n")
        self.resolved = self.write(package.PACKAGE + "/Package.resolved", json.dumps({
            "version": 3, "pins": [{"identity": "fixture", "kind": "remoteSourceControl",
                                     "location": "https://example.invalid/fixture.git",
                                     "state": {"revision": "a" * 40, "version": "1.0.0"}}]}))

    def write(self, path, text):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text, encoding="utf-8")
        return file

    def runner(self, *, discovery="AreaChainCoreTests.IdentityTests/testIdentity\n", output=None, code=0):
        if output is None:
            output = "Test Case '-[AreaChainCoreTests.IdentityTests testIdentity]' passed (0.001 seconds).\n"

        def run(command, root, timeout):
            with (root / "build/.build.lock").open("a+") as lock:
                with self.assertRaises(BlockingIOError):
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            if command[-1] == "list":
                return 0, discovery, "", 0.1
            return code, output, "", 0.1
        return run

    def run_checks(self, **options):
        with patch.object(package, "compile_contract_check", return_value=quality.gate("package-type-contracts", "passed")):
            return package.run_checks(self.root, self.runner(**options), quality.gate)

    def test_nonzero_discovery_and_execution_are_bound_to_source_and_same_lock(self):
        checks = self.run_checks()
        self.assertTrue(all(c["status"] == "passed" for c in checks))
        self.assertEqual(checks[0]["discoveredCount"], 1)
        self.assertEqual(checks[1]["executed"], 1)
        self.assertEqual(checks[1]["skipped"], 0)
        self.assertIn(str(self.source.relative_to(self.root)), checks[-1]["sourceFiles"])
        self.assertEqual(len(checks[-1]["sourceDigest"]), 64)

    def test_empty_discovery_prevents_test_run_and_is_not_passed(self):
        checks = self.run_checks(discovery="build complete\n")
        self.assertEqual(checks[0]["status"], "failed")
        self.assertEqual(checks[1]["status"], "blocked")
        self.assertIn("未到达", checks[1]["detail"])

    def test_skipped_and_missing_testcases_fail_even_with_exit_zero(self):
        skipped = "Test Case '-[AreaChainCoreTests.IdentityTests testIdentity]' skipped (0.001 seconds).\n"
        self.assertEqual(self.run_checks(output=skipped)[1]["status"], "failed")
        for output in ("Executed 50 tests, with 0 failures", "Test run with 0 tests passed"):
            with self.subTest(output=output):
                self.assertEqual(self.run_checks(output=output)[1]["status"], "blocked")

    def test_test_failure_and_nonzero_exit_are_not_masked(self):
        failed = "Test Case '-[AreaChainCoreTests.IdentityTests testIdentity]' failed (0.001 seconds).\n"
        for output, code in ((failed, 0), (None, 1)):
            with self.subTest(code=code):
                self.assertEqual(self.run_checks(output=output, code=code)[1]["status"], "failed")

    def test_duplicate_or_wrong_test_id_cannot_replace_missing_test(self):
        passed = "Test Case '-[AreaChainCoreTests.IdentityTests testIdentity]' passed (0.001 seconds).\n"
        self.assertEqual(self.run_checks(output=passed + passed)[1]["status"], "failed")
        other = passed.replace("testIdentity", "testOther")
        self.assertEqual(self.run_checks(output=other)[1]["status"], "failed")

    def test_unrecognized_or_previous_run_summary_cannot_prove_current_run(self):
        self.write("build/AreaChainCore/test-results.xml", '<testsuites><testcase/></testsuites>')
        checks = self.run_checks(output="build completed\n")
        self.assertEqual(checks[1]["status"], "blocked")

    def test_execution_evidence_preserves_runtime_and_assertion_diagnostics_beyond_summary_tail(self):
        diagnostic = "Test host SQLite runtime=fixture source_id=pinned compile_options=[fixture]"
        output = diagnostic + "\n" + "unrelated diagnostic\n" * 30
        output += "Test Case '-[AreaChainCoreTests.IdentityTests testIdentity]' passed (0.001 seconds).\n"
        checks = self.run_checks(output=output)
        self.assertEqual(checks[1]["status"], "passed")
        self.assertEqual(checks[1]["executionOutput"], output)

    def test_build_only_reports_tests_skipped(self):
        with patch.object(package, "command_check", return_value=(quality.gate("package-build", "passed"), "")):
            checks = package.run_checks(self.root, None, quality.gate, build_only=True)
        self.assertEqual(checks[1]["status"], "skipped")

    def test_source_change_while_waiting_prevents_commands(self):
        @contextmanager
        def changed_lock(root):
            self.source.write_text("struct Changed {}\n")
            yield
        with patch.object(package, "build_lock", changed_lock):
            checks = package.run_checks(self.root, lambda *a: self.fail("must not execute"), quality.gate)
        self.assertEqual(checks[0]["status"], "blocked")

    def test_source_addition_during_run_invalidates_result(self):
        runner = self.runner()
        def changing(command, root, timeout):
            result = runner(command, root, timeout)
            self.write(package.PACKAGE + "/Sources/CoreContracts/Added.swift", "struct Added {}\n")
            return result
        with patch.object(package, "compile_contract_check", return_value=quality.gate("types", "passed")):
            checks = package.run_checks(self.root, changing, quality.gate)
        self.assertEqual(checks[-1]["status"], "blocked")

    def test_lock_timeout_does_not_remove_lock_or_run_command(self):
        path = self.write("build/.build.lock", "existing holder\n")
        with path.open("a+") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with self.assertRaises(TimeoutError):
                with package.build_lock(self.root, timeout=0):
                    self.fail("lock must remain held")
        self.assertEqual(path.read_text(), "existing holder\n")

    def test_snapshots_include_fixtures_but_ignore_generated_files(self):
        fixture = self.write(package.PACKAGE + "/Tests/Compile.swift.fixture", "let a = 1")
        self.write(package.PACKAGE + "/.build/Generated.swift", "bad")
        state = package.snapshot(self.root)
        self.assertIn(str(fixture.relative_to(self.root)), state)
        self.assertFalse(any(".build/" in name for name in state))

    def test_missing_dependency_lock_prevents_every_package_command(self):
        self.resolved.unlink()
        checks = package.run_checks(self.root, lambda *a: self.fail("must not resolve implicitly"), quality.gate)
        self.assertTrue(all(c["status"] == "blocked" for c in checks))
        self.assertIn("Package.resolved", checks[0]["detail"])

    def test_resolved_file_is_in_source_identity_and_changes_invalidate_result(self):
        before = package.snapshot(self.root)
        self.assertIn(str(self.resolved.relative_to(self.root)), before)
        runner = self.runner()
        def changing(command, root, timeout):
            result = runner(command, root, timeout)
            self.resolved.write_text(self.resolved.read_text() + "\n")
            return result
        with patch.object(package, "compile_contract_check", return_value=quality.gate("types", "passed")):
            checks = package.run_checks(self.root, changing, quality.gate)
        self.assertEqual(checks[-1]["status"], "blocked")

    def test_all_package_phases_force_the_frozen_resolved_versions(self):
        commands = []
        runner = self.runner()
        def recording(command, root, timeout):
            commands.append(command)
            return runner(command, root, timeout)
        with patch.object(package, "compile_contract_check", return_value=quality.gate("types", "passed")) as types:
            checks = package.run_checks(self.root, recording, quality.gate)
        self.assertTrue(all(c["status"] == "passed" for c in checks))
        self.assertEqual(len(commands), 2)
        for command in commands:
            self.assertIn("--force-resolved-versions", command)
        self.assertIn("--force-resolved-versions", types.call_args.args[3])
        commands.clear()
        checks = package.run_checks(self.root, recording, quality.gate, build_only=True)
        self.assertIn("--force-resolved-versions", commands[0])
        self.assertEqual(checks[0]["status"], "passed")

    def probe_runner(self, *, build_code=0, bin_path=None, executable=True, configuration="debug"):
        self.write(package.PACKAGE + "/Sources/TaskStoreProcessProbe/main.swift", "// synthetic helper\n")
        binary = self.write(f"build/AreaChainCore/{configuration}/TaskStoreProcessProbe", "synthetic executable\n")
        binary.chmod(0o755 if executable else 0o644)
        commands = []
        original = self.runner()
        def run(command, root, timeout):
            with (root / "build/.build.lock").open("a+") as lock:
                with self.assertRaises(BlockingIOError):
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            commands.append(command)
            if "--product" in command:
                return build_code, "helper build", "", 0.1
            if command[-1] == "--show-bin-path":
                return 0, str(bin_path or binary.parent) + "\n", "", 0.1
            if command[:2] == ["otool", "-L"]:
                return 0, str(binary) + ":\n /usr/lib/libsqlite3.dylib\n", "", 0.1
            return original(command, root, timeout)
        return binary, commands, run

    def test_process_helper_is_built_under_same_lock_before_tests_and_not_counted_as_test(self):
        binary, commands, run = self.probe_runner()
        with patch.object(package.sys, "platform", "darwin"), \
                patch.object(package, "compile_contract_check", return_value=quality.gate("types", "passed")):
            checks = package.run_checks(self.root, run, quality.gate)
        self.assertTrue(all(c["status"] == "passed" for c in checks))
        self.assertIn("--product", commands[0])
        self.assertIn("--force-resolved-versions", commands[0])
        self.assertEqual(commands[3][-1], "list")
        helper = next(c for c in checks if c["name"] == "package-process-helper")
        self.assertEqual(helper["binaryPath"], str(binary))
        self.assertEqual(len(helper["binarySha256"]), 64)
        tests = next(c for c in checks if c["name"] == "package-tests")
        self.assertEqual(tests["executed"], 1)

    def test_helper_failure_or_unsafe_missing_binary_blocks_test_execution(self):
        for options in ({"build_code": 1}, {"executable": False}, {"bin_path": self.root.parent}):
            with self.subTest(options=options):
                _, commands, run = self.probe_runner(**options)
                with patch.object(package.sys, "platform", "darwin"):
                    checks = package.run_checks(self.root, run, quality.gate)
                self.assertFalse(any(command[-1] == "list" for command in commands))
                self.assertEqual(next(c for c in checks if c["name"] == "package-tests")["status"], "blocked")

    def test_helper_symlink_cannot_escape_scratch(self):
        binary, commands, run = self.probe_runner()
        outside = self.write("outside-helper", "external executable\n")
        outside.chmod(0o755)
        binary.unlink()
        binary.symlink_to(outside)
        with patch.object(package.sys, "platform", "darwin"):
            checks = package.run_checks(self.root, run, quality.gate)
        self.assertEqual(checks[0]["status"], "blocked")
        self.assertFalse(any(command[-1] == "list" for command in commands))

    def test_non_macos_reports_probe_skipped_without_launching_or_counting_it(self):
        _, commands, run = self.probe_runner()
        with patch.object(package.sys, "platform", "linux"), \
                patch.object(package, "compile_contract_check", return_value=quality.gate("types", "passed")):
            checks = package.run_checks(self.root, run, quality.gate)
        self.assertEqual(checks[0]["status"], "skipped")
        self.assertFalse(any("--product" in command for command in commands))
        self.assertEqual(next(c for c in checks if c["name"] == "package-tests")["executed"], 1)

    def test_experiment_is_opt_in_and_runs_under_original_lock_only_after_functional_checks(self):
        _, _, run = self.probe_runner()
        def experiment_run(root, binary, scale, digest, make_gate, **options):
            with (root / "build/.build.lock").open("a+") as lock:
                with self.assertRaises(BlockingIOError):
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.assertEqual(scale, 10)
            self.assertEqual(digest, package.fingerprint(package.snapshot(root)))
            return quality.gate("storage-experiment", "passed")
        with patch.object(package.sys, "platform", "darwin"), \
                patch.object(package, "compile_contract_check", return_value=quality.gate("types", "passed")), \
                patch.object(package.storage_experiment_gate, "run", side_effect=experiment_run) as measure:
            package.run_checks(self.root, run, quality.gate)
            measure.assert_not_called()
            checks = package.run_checks(self.root, run, quality.gate, storage_scale=10)
            measure.assert_called_once()
            self.assertTrue(all(c["status"] == "passed" for c in checks))
        _, _, failed = self.probe_runner(build_code=1)
        with patch.object(package.sys, "platform", "darwin"), \
                patch.object(package.storage_experiment_gate, "run") as measure:
            checks = package.run_checks(self.root, failed, quality.gate, storage_scale=10)
            measure.assert_not_called()
            self.assertEqual(next(c for c in checks if c["name"] == "storage-experiment")["status"], "blocked")

    def test_source_symlink_outside_repository_is_blocked(self):
        self.source.unlink()
        self.source.symlink_to(Path(__file__).resolve())
        checks = package.run_checks(self.root, lambda *a: self.fail("must not execute"), quality.gate)
        self.assertTrue(all(c["status"] == "blocked" for c in checks))

    def test_package_only_and_mixed_scopes_keep_app_behavior(self):
        paths = [package.PACKAGE + "/Sources/CoreContracts/Identity.swift", "docs/redesign.md"]
        self.assertEqual(quality.infer_profile(paths, self.root), "swift")
        self.assertEqual(quality.package_scope(self.root, paths, "swift", [])[0:2], (True, False))
        mixed = paths + ["AreaChain/Domain/Identity.swift"]
        self.assertEqual(quality.package_scope(self.root, mixed, "swift", [])[0:2], (True, True))
        self.assertEqual(quality.package_scope(self.root, paths, "swift", ["AreaChainTests/SomeTests"])[0:2], (True, True))
        self.assertEqual(scope.plan_swift_tests(self.root, paths), {"filters": [], "notes": [], "unresolved": []})
        self.assertEqual(scope.plan_swift_tests(self.root, paths, ui_mode=True)["unresolved"], [])

    def test_widget_resources_and_build_configuration_require_app_build(self):
        package_file = str(self.source.relative_to(self.root))
        for consumer in ("AreaChainWidget/AreaChainWidget.swift", "AreaChainWidget/Info.plist",
                         "AreaChainWidget/AreaChainWidget.entitlements", "AreaChainWidget/Assets.xcassets/Contents.json",
                         "AreaChain/Resources/Localizable.xcstrings", "Config/QA.xcconfig", "Config/AppInfo.plist",
                         "AreaChain.xcodeproj/xcshareddata/xcschemes/AreaChain.xcscheme",
                         "scripts/build.sh", "scripts/signing.py"):
            with self.subTest(consumer=consumer):
                paths = [package_file, consumer]
                self.assertEqual(quality.package_scope(self.root, paths, "swift", [])[0:2], (True, True))
        paths = [package_file, "docs/redesign.md", "scripts/quality_gate.py", "scripts/swift_package_gate.py"]
        self.assertEqual(quality.package_scope(self.root, paths, "swift", [])[0:2], (True, False))

    def test_lint_and_source_scan_never_include_package_generated_files(self):
        generated = self.write(package.PACKAGE + "/.build/Generated.swift", "struct Generated {}")
        with patch.object(quality.shutil, "which", return_value="swiftlint"), \
                patch.object(quality, "run_command", return_value=(0, "", "", 0.1)) as run:
            quality.run_swiftlint(self.root, [str(self.source.relative_to(self.root))], package_only=True)
        command = run.call_args.args[0]
        self.assertIn(str(self.source.relative_to(self.root)), command)
        self.assertNotIn(str(generated.relative_to(self.root)), command)
        self.assertNotIn("AreaChain", command)
        self.assertNotIn(generated, quality.source_paths(self.root, []))

    def test_profile_executes_package_and_only_builds_app_when_app_changed(self):
        package_file = str(self.source.relative_to(self.root))
        for paths, expected_app in (([package_file], False),
                                    ([package_file, "docs/redesign.md", "scripts/swift_package_gate.py"], False),
                                    ([package_file, "AreaChain/Domain/Rule.swift"], True),
                                    ([package_file, "AreaChainWidget/AreaChainWidget.swift"], True),
                                    ([package_file, "AreaChainWidget/Info.plist"], True),
                                    ([package_file, "AreaChainWidget/AreaChainWidget.entitlements"], True),
                                    ([package_file, "Config/QA.xcconfig"], True)):
            with self.subTest(paths=paths), \
                    patch.object(quality, "changed_files", return_value=paths), \
                    patch.object(quality, "run_workflow_check", return_value=quality.gate("workflow", "passed")), \
                    patch.object(quality, "run_diff_check", return_value=quality.gate("diff", "passed")), \
                    patch.object(quality, "run_performance_contract", return_value=quality.gate("performance", "passed")), \
                    patch.object(quality, "run_python_tests", return_value=quality.gate("scripts", "passed")), \
                    patch.object(quality, "run_swiftlint", return_value=quality.gate("lint", "passed")), \
                    patch.object(package, "run_checks", return_value=[quality.gate("package-tests", "failed")]) as pack, \
                    patch.object(quality, "run_swift_build", return_value=quality.gate("build", "passed")) as build, \
                    patch.object(quality, "swift_test_checks", return_value=[]) as app:
                report = quality.run_profile(self.root, "swift")
            self.assertEqual(report["status"], "failed")
            pack.assert_called_once()
            self.assertEqual(build.called, expected_app)
            self.assertEqual(app.called, expected_app)
            if expected_app:
                self.assertEqual(app.call_args.args[1], paths[1:])

    def test_typecheck_environment_errors_are_not_expected_rejections(self):
        for name in ("Valid", "IdentityMismatch", "RevisionMismatch", "InvocationMismatch"):
            self.write(package.PACKAGE + f"/Tests/AreaChainCoreTests/CompileFixtures/{name}.swift.fixture", "let x = 1")
        (self.root / "build/AreaChainCore").mkdir(parents=True)
        def run(command, root, timeout):
            if command[-1] == "--show-bin-path":
                return 0, str(root / "build/AreaChainCore/debug") + "\n", "", 0.1
            if command[-1].endswith("Valid.swift"):
                return 0, "", "", 0.1
            return 1, "", "error: missing SDK", 0.1
        result = package.compile_contract_check(self.root, run, quality.gate, [])
        self.assertEqual(result["status"], "failed")
        self.assertIn("missing SDK", result["detail"])

    def test_release_propagates_to_helper_discovery_execution_and_fixture_location(self):
        _, commands, original = self.probe_runner()
        binary = self.write("build/AreaChainCore/release/TaskStoreProcessProbe", "release executable")
        binary.chmod(0o755)
        def runner(command, root, timeout):
            result = original(command, root, timeout)
            if command[-1] == "--show-bin-path":
                return 0, str(binary.parent) + "\n", "", 0.1
            return result
        with patch.object(package.sys, "platform", "darwin"), \
                patch.object(package, "compile_contract_check", return_value=quality.gate("types", "passed")) as fixture:
            checks = package.run_checks(self.root, runner, quality.gate, configuration="release")
        self.assertTrue(all(c["status"] == "passed" for c in checks))
        for command in commands:
            if command[0] == "swift":
                self.assertEqual(command[command.index("--configuration") + 1], "release")
                self.assertIn("--force-resolved-versions", command)
        options = fixture.call_args.args[3]
        self.assertEqual(options[options.index("--configuration") + 1], "release")
        _, _, debug_runner = self.probe_runner()
        with patch.object(package.sys, "platform", "darwin"):
            checks = package.run_checks(self.root, debug_runner, quality.gate, configuration="release")
        self.assertEqual(checks[0]["status"], "blocked")


    def test_release_fixture_uses_release_modules_and_still_rejects_zero_or_skipped_tests(self):
        (self.root / "build/AreaChainCore").mkdir(parents=True)
        for name in ("Valid", "IdentityMismatch", "RevisionMismatch", "InvocationMismatch"):
            self.write(package.PACKAGE + f"/Tests/AreaChainCoreTests/CompileFixtures/{name}.swift.fixture", "let x = 1")
        commands = []
        def runner(command, root, timeout):
            commands.append(command)
            if command[-1] == "--show-bin-path":
                return 0, str(root / "build/AreaChainCore/release") + "\n", "", 0.1
            return (0, "", "", 0.1) if command[-1].endswith("Valid.swift") else (1, "cannot convert value of type X", "", 0.1)
        result = package.compile_contract_check(self.root, runner, quality.gate, ["--configuration", "release"])
        self.assertEqual(result["status"], "passed")
        self.assertTrue(all(str(self.root / "build/AreaChainCore/release/Modules") in c for c in commands[1:]))
        for options in ({"discovery": "none"}, {"output": "Test Case '-[AreaChainCoreTests.IdentityTests testIdentity]' skipped (0.001 seconds)."}):
            with self.subTest(options=options), patch.object(package, "compile_contract_check", return_value=quality.gate("types", "passed")):
                checks = package.run_checks(self.root, self.runner(**options), quality.gate, configuration="release")
                self.assertNotEqual(next(c for c in checks if c["name"] == "package-tests")["status"], "passed")


    def test_discovery_relink_records_actual_helper_before_execution(self):
        binary, commands, original = self.probe_runner(configuration="release")
        original_bytes = binary.read_bytes()
        def runner(command, root, timeout):
            result = original(command, root, timeout)
            if command[-1] == "list":
                binary.write_bytes(b"testable relinked helper")
            if "--skip-build" in command:
                self.assertEqual(binary.read_bytes(), b"testable relinked helper")
            return result
        with patch.object(package.sys, "platform", "darwin"), \
                patch.object(package, "compile_contract_check", return_value=quality.gate("types", "passed")):
            checks = package.run_checks(self.root, runner, quality.gate, configuration="release")
        helper = next(c for c in checks if c["name"] == "package-process-helper")
        import hashlib
        self.assertEqual(helper["preDiscoveryBinarySha256"], hashlib.sha256(original_bytes).hexdigest())
        self.assertEqual(helper["binarySha256"], hashlib.sha256(binary.read_bytes()).hexdigest())
        self.assertEqual(helper["binaryIdentityPhase"], "afterDiscoveryBeforeExecution")
        self.assertTrue(helper["binaryUnchangedAfterExecution"])
        self.assertEqual(sum(c[:2] == ["otool", "-L"] for c in commands), 2)

    def test_helper_change_during_execution_or_experiment_blocks_identity(self):
        for stage in ("tests", "experiment"):
            binary, _, original = self.probe_runner()
            def runner(command, root, timeout):
                result = original(command, root, timeout)
                if stage == "tests" and "--skip-build" in command:
                    binary.write_text("changed during tests")
                return result
            def measure(*args, **options):
                binary.write_text("changed during experiment")
                return quality.gate("storage-experiment", "passed")
            with self.subTest(stage=stage), patch.object(package.sys, "platform", "darwin"), \
                    patch.object(package, "compile_contract_check", return_value=quality.gate("types", "passed")), \
                    patch.object(package.storage_experiment_gate, "run", side_effect=measure) as experiment:
                checks = package.run_checks(self.root, runner, quality.gate, storage_scale=10)
                helper = next(c for c in checks if c["name"] == "package-process-helper")
                self.assertEqual(helper["status"], "blocked")
                self.assertFalse(helper["binaryUnchangedAfterExecution"])
                if stage == "tests": experiment.assert_not_called()

    def test_release_symlink_to_debug_helper_is_rejected_even_within_scratch(self):
        release = self.root / "build/AreaChainCore/release"
        binary, _, runner = self.probe_runner(bin_path=release)
        release.mkdir(parents=True)
        (release / binary.name).symlink_to(binary)
        with patch.object(package.sys, "platform", "darwin"):
            checks = package.run_checks(self.root, runner, quality.gate, configuration="release")
        self.assertEqual(checks[0]["status"], "blocked")



if __name__ == "__main__":
    unittest.main()
