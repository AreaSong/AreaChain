import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


BUILD_SCRIPT = Path(__file__).resolve().parents[1] / "build.sh"
GATE_KEYS = ["AREACHAIN_SYSTEM_KEYCHAIN_QA", "AREACHAIN_SYSTEM_KEYCHAIN_RUN_ID", "AREACHAIN_SYSTEM_KEYCHAIN_PHASE"]
PASS_COUNTS = {"passedTests": 1, "failedTests": 0, "skippedTests": 0, "expectedFailures": 0}
PASS_SUMMARY = {**PASS_COUNTS, "result": "Passed", "totalTestCount": 1, "devicesAndConfigurations": [PASS_COUNTS]}


class BuildCommandTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="areachain-build-tests-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        (self.root / "scripts").mkdir()
        (self.root / "bin").mkdir()
        shutil.copy2(BUILD_SCRIPT, self.root / "scripts/build.sh")
        # 复制路由脚本及其固定vendor依赖；守护只认QA标识，夹具不会切换真实前台。
        for helper in ("swift_test_scope.py", "swiftsoup_vendor_gate.py", "keep_front.py", "xcode_test_result.py"):
            shutil.copy2(BUILD_SCRIPT.parent / helper, self.root / "scripts" / helper)
        self.trace = self.root / "trace.jsonl"
        common = (
            "import json, os, sys\nfrom pathlib import Path\n"
            "record = {'tool': Path(sys.argv[0]).name, 'args': sys.argv[1:], "
            "'qa': {k:v for k,v in os.environ.items() if 'AREACHAIN_SYSTEM_KEYCHAIN_' in k}}\n"
            "with open(os.environ['AREACHAIN_TEST_TRACE'], 'a') as stream: stream.write(json.dumps(record)+'\\n')\n"
        )
        checker = self.root / "scripts/signing.py"
        checker.write_text(common + "print(json.dumps({'mode': os.environ.get('AREACHAIN_TEST_MODE', 'local')}))\n")
        require_lock = (
            "import fcntl\n"
            "with open('build/.build.lock', 'a+') as lock:\n"
            "    try: fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)\n"
            "    except BlockingIOError: pass\n"
            "    else: sys.exit(91)\n"
        )
        (self.root / "scripts/qa_identity.py").write_text(common + require_lock +
            "sys.exit(int(os.environ.get('AREACHAIN_TEST_QA_VERIFY_EXIT', '0')))\n")
        xcode = (
            "if '-resultBundlePath' in sys.argv:\n"
            "    if os.environ.get('AREACHAIN_TEST_MISSING_RESULT') != '1':\n"
            "        Path(sys.argv[sys.argv.index('-resultBundlePath') + 1]).mkdir()\n"
            "    testing = sys.argv[-1] in {'test', 'test-without-building'}\n"
            "    print('Xcode test stdout' if testing else 'Xcode build stdout')\n"
            "    if os.environ.get('AREACHAIN_TEST_XCODE_LONG_DIAGNOSTIC') == '1':\n"
            "        print('build noise\\n' * 120, file=sys.stderr)\n"
            "        print('Fixture.swift:102:37: error: use the exact call', file=sys.stderr)\n"
            "        print('ordinary warning output\\n' * 120, file=sys.stderr)\n"
            "    key = 'AREACHAIN_TEST_XCODE_EXIT' if testing else 'AREACHAIN_TEST_XCODE_BUILD_EXIT'\n"
            "    sys.exit(int(os.environ.get(key, '0')))\n"
        )
        xcresult = require_lock + (
            "assert sys.argv[1:-1] == ['xcresulttool', 'get', 'test-results', 'summary', '--path']\n"
            "assert Path(sys.argv[-1]).is_dir()\n"
            "code = int(os.environ.get('AREACHAIN_TEST_XCRESULT_EXIT', '0'))\n"
            "if code: print('xcresulttool mock error', file=sys.stderr)\n"
            f"print(os.environ.get('AREACHAIN_TEST_SUMMARY', {json.dumps(PASS_SUMMARY)!r}))\n"
            "sys.exit(code)\n"
        )
        test_stubs = {"xcodebuild": xcode, "xcrun": xcresult}
        for name in ("xcodebuild", "xcrun", "pkill", "ditto", "open"):
            stub = self.root / "bin" / name
            stub.write_text("#!/usr/bin/env python3\n" + common + test_stubs.get(name, "sys.exit(99)\n"))
            stub.chmod(0o755)
        self.environment = dict(os.environ, PATH=str(self.root / "bin") + os.pathsep + os.environ["PATH"],
                                AREACHAIN_TEST_TRACE=str(self.trace))

    def invoke(self, *arguments):
        return subprocess.run(["/bin/bash", str(self.root / "scripts/build.sh"), *arguments],
                              env=self.environment, capture_output=True, text=True, timeout=10)

    def records(self):
        return [json.loads(line) for line in self.trace.read_text().splitlines()] if self.trace.exists() else []

    def xcode_call(self):
        return next(record for record in self.records() if record["tool"] == "xcodebuild")

    def test_default_build_never_installs_or_starts_app(self):
        result = self.invoke()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.xcode_call()["args"][-1], "build")
        self.assertIn("-disableAutomaticPackageResolution", self.xcode_call()["args"])
        self.assertIn("-onlyUsePackageVersionsFromResolvedFile", self.xcode_call()["args"])
        self.assertNotIn("-allowProvisioningUpdates", self.xcode_call()["args"])
        self.assertFalse({"pkill", "ditto", "open"} & {row["tool"] for row in self.records()})

    def test_release_selects_release_and_verifies_its_artifact(self):
        result = self.invoke("release")
        self.assertEqual(result.returncode, 0, result.stderr)
        args = self.xcode_call()["args"]
        self.assertEqual(args[args.index("-configuration") + 1], "Release")
        verifier = self.records()[-1]["args"]
        self.assertIn("verify", verifier)
        self.assertTrue(verifier[-1].endswith("/Release/AreaChain.app"))

    def test_explicit_qa_uses_shared_identity_and_separate_product_without_personal_settings(self):
        for command in ("qa", "qa-compile"):
            with self.subTest(command=command):
                if self.trace.exists():
                    self.trace.unlink()
                for key in GATE_KEYS + ["TEST_RUNNER_" + key for key in GATE_KEYS]:
                    self.environment[key] = "not-authorized"
                result = self.invoke(command)
                self.assertEqual(result.returncode, 0, result.stderr)
                args = self.xcode_call()["args"]
                self.assertEqual(args[-1], "build-for-testing")
                self.assertIn("Config/QA.xcconfig", args)
                self.assertIn("AREACHAIN_QA_IDENTIFIER=com.areachain.privacy-qa", args)
                self.assertIn("AREACHAIN_QA_ENTITLEMENTS=" + str(self.root / "Config/QA.entitlements"), args)
                self.assertTrue(args[args.index("-derivedDataPath") + 1].endswith("/build/PrivacyQA"))
                self.assertEqual(self.xcode_call()["qa"], {})
                expected = ["xcodebuild", "qa_identity.py"]
                if command == "qa":
                    expected += ["xcodebuild", "xcrun", "qa_identity.py"]
                self.assertEqual([row["tool"] for row in self.records()], expected)
                if command == "qa":
                    self.assertEqual(self.records()[2]["args"][-1], "test-without-building")
                    self.assertEqual(self.records()[2]["qa"], {})

    def test_qa_batch_keeps_artifact_and_expected_identity_together(self):
        result = self.invoke("qa", "--qa-batch", "cm2", "--only-testing", "AreaChainTests/AppStartupTests")
        self.assertEqual(result.returncode, 0, result.stderr)
        for call in self.records():
            if call["tool"] == "xcodebuild":
                self.assertIn("AREACHAIN_QA_IDENTIFIER=com.areachain.privacy-qa.cm2", call["args"])
                self.assertIn("-only-testing:AreaChainTests/AppStartupTests", call["args"])
                self.assertTrue(call["args"][call["args"].index("-derivedDataPath") + 1].endswith("PrivacyQA-cm2"))
            elif call["tool"] == "qa_identity.py":
                self.assertEqual(call["args"][-2:], ["--expected-identifier", "com.areachain.privacy-qa.cm2"])
                self.assertIn("PrivacyQA-cm2/", call["args"][0])

    def test_interactive_qa_only_builds_and_verifies_separate_minimal_product(self):
        result = self.invoke("qa-compile", "--qa-interactive")
        self.assertEqual(result.returncode, 0, result.stderr)
        call = self.xcode_call()["args"]
        self.assertEqual(call[-1], "build")
        self.assertIn("AREACHAIN_QA_IDENTIFIER=com.areachain.privacy-qa.interactive", call)
        self.assertIn("AREACHAIN_QA_FLAGS=AREACHAIN_INTERACTIVE_QA", call)
        self.assertIn("AREACHAIN_QA_MODE=interactive", call)
        self.assertTrue(call[call.index("-derivedDataPath") + 1].endswith("PrivacyQA-interactive"))
        self.assertEqual([row["tool"] for row in self.records()], ["xcodebuild", "qa_identity.py"])
        self.assertIn("interactive", self.records()[-1]["args"])

    def test_interactive_flag_cannot_run_tests_or_normal_build(self):
        for command in ("qa", "test", "build", "release"):
            result = self.invoke(command, "--qa-interactive")
            self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.records(), [])

    def test_testing_batch_cannot_collide_with_interactive_product_directory(self):
        for batch in ("interactive", "foo-interactive", "foo-interactive-interactive"):
            for command in ("qa", "qa-compile"):
                self.assertNotEqual(self.invoke(command, "--qa-batch", batch).returncode, 0)
        self.assertEqual(self.records(), [])

    def test_qa_verification_failure_never_runs_tests(self):
        self.environment["AREACHAIN_TEST_QA_VERIFY_EXIT"] = "17"
        result = self.invoke("qa")
        self.assertEqual(result.returncode, 17)
        self.assertEqual([row["tool"] for row in self.records()], ["xcodebuild", "qa_identity.py"])

    def test_successive_test_commands_verify_only_their_distinct_result_bundles(self):
        for command in ("qa", "test", "qa"):
            result = self.invoke(command)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("1 项通过", result.stdout)
        runs = [record["args"] for record in self.records() if "-resultBundlePath" in record["args"]]
        bundles = [run[run.index("-resultBundlePath") + 1] for run in runs]
        self.assertEqual(len(bundles), 5)
        self.assertEqual(len(set(bundles)), len(bundles))
        test_bundles = [bundle for run, bundle in zip(runs, bundles) if run[-1] in ("test", "test-without-building")]
        build_bundles = [bundle for run, bundle in zip(runs, bundles) if run[-1] == "build-for-testing"]
        self.assertEqual([record["args"][-1] for record in self.records() if record["tool"] == "xcrun"], test_bundles)
        self.assertTrue(all(Path(path).is_dir() and path.endswith(".xcresult") for path in bundles))
        self.assertTrue(Path(test_bundles[0]).is_relative_to(self.root / "build/PrivacyQA/Logs/Test"))
        self.assertTrue(Path(test_bundles[1]).is_relative_to(self.root / "build/local-DerivedData/Logs/Test"))
        self.assertTrue(all(Path(path).is_relative_to(self.root / "build/PrivacyQA/Logs/Build") for path in build_bundles))

    def test_qa_preflight_failure_reports_its_own_path_and_preserves_65(self):
        self.environment["AREACHAIN_TEST_XCODE_BUILD_EXIT"] = "65"
        self.environment["AREACHAIN_TEST_XCODE_LONG_DIAGNOSTIC"] = "1"
        paths = []
        for missing in (False, True):
            with self.subTest(missing=missing):
                if self.trace.exists():
                    self.trace.unlink()
                self.environment["AREACHAIN_TEST_MISSING_RESULT"] = "1" if missing else "0"
                result = self.invoke("qa", "--no-keep-front")
                self.assertEqual(result.returncode, 65)
                self.assertIn("Fixture.swift:102:37: error: use the exact call", result.stderr)
                self.assertEqual([row["tool"] for row in self.records()], ["xcodebuild"])
                args = self.xcode_call()["args"]
                self.assertEqual(args[-1], "build-for-testing")
                path = args[args.index("-resultBundlePath") + 1]
                paths.append(path)
                self.assertIn(f"Xcode 编译结果包：{path}", result.stdout)
                self.assertIn("Xcode 编译结果包状态：" + ("未生成" if missing else "目录已生成"), result.stdout)
                self.assertNotIn("Xcode 测试结果包：", result.stdout)
                self.assertEqual(Path(path).is_dir(), not missing)
        self.assertNotEqual(*paths)

    def test_current_result_missing_does_not_reuse_a_previous_success(self):
        self.assertEqual(self.invoke("qa").returncode, 0)
        self.trace.unlink()
        self.environment["AREACHAIN_TEST_MISSING_RESULT"] = "1"
        result = self.invoke("qa")
        self.assertEqual(result.returncode, 4)
        self.assertIn("本次结果包缺失", result.stderr)
        self.assertNotIn("xcrun", [record["tool"] for record in self.records()])

    def test_exit_zero_cannot_mask_missing_execution_or_unreadable_results(self):
        cases = [
            ({"result": "unknown", "totalTestCount": 0, "devicesAndConfigurations": []}, 0),
            ({**PASS_SUMMARY, "devicesAndConfigurations": [
                {"passedTests": 0, "failedTests": 0, "skippedTests": 3, "expectedFailures": 0}]}, 0),
            ({**PASS_SUMMARY, "result": "Failed"}, 0),
            (None, 13),
            (None, 0),
        ]
        for data, code in cases:
            with self.subTest(data=data, code=code):
                self.environment["AREACHAIN_TEST_SUMMARY"] = json.dumps(data) if data is not None else "not json"
                self.environment["AREACHAIN_TEST_XCRESULT_EXIT"] = str(code)
                result = self.invoke("qa")
                self.assertEqual(result.returncode, 4)
                self.assertIn("Xcode test stdout", result.stdout)
                self.assertIn("Xcode 测试结果未通过", result.stderr)
                if code:
                    self.assertIn("xcresulttool mock error", result.stderr)

    def test_xcode_failure_keeps_original_status_and_result_path(self):
        self.environment["AREACHAIN_TEST_XCODE_EXIT"] = "65"
        for command in ("qa", "test"):
            with self.subTest(command=command):
                result = self.invoke(command)
                self.assertEqual(result.returncode, 65)
                self.assertIn("Xcode test stdout", result.stdout)
                self.assertIn("Xcode 测试结果包：", result.stdout)
                self.assertIn("Xcode 测试结果包状态：目录已生成", result.stdout)
        self.assertNotIn("xcrun", [record["tool"] for record in self.records()])

    def test_qa_keeps_exact_xctest_and_swift_testing_method_selectors(self):
        xctest = "AreaChainTests/LegacyTests/testCase"
        swift_testing = "AreaChainTests/ValueTests/testCase(language:minimum:)"
        summary = {**PASS_SUMMARY, "totalTestCount": 2, "passedTests": 2, "devicesAndConfigurations": [
            {"passedTests": 4, "failedTests": 0, "skippedTests": 1, "expectedFailures": 0}]}
        self.environment["AREACHAIN_TEST_SUMMARY"] = json.dumps(summary)
        result = self.invoke("qa", "--only-testing", xctest, "--only-testing", swift_testing)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("2 个方法，4 项通过，0 项预期失败，1 项跳过", result.stdout)
        for call in (row for row in self.records() if row["tool"] == "xcodebuild"):
            self.assertIn(f"-only-testing:{xctest}", call["args"])
            self.assertIn(f"-only-testing:{swift_testing}", call["args"])

    def test_invalid_qa_batch_stops_before_tools(self):
        for args in [("build", "--qa-batch", "cm2"), ("qa", "--qa-batch", "../app"),
                     ("qa", "--qa-batch", ""), ("qa", "--qa-batch", "x.y"), ("qa", "--qa-batch")]:
            with self.subTest(args=args):
                self.assertNotEqual(self.invoke(*args).returncode, 0)
                self.assertEqual(self.records(), [])

    def test_read_only_check_does_not_start_a_build(self):
        self.assertEqual(self.invoke("check-signing").returncode, 0)
        self.assertEqual([row["tool"] for row in self.records()], ["signing.py"])

    def test_provisioning_requires_explicit_development_opt_in(self):
        self.environment["AREACHAIN_TEST_MODE"] = "development"
        self.assertEqual(self.invoke("build", "--allow-provisioning").returncode, 0)
        self.assertIn("-allowProvisioningUpdates", self.xcode_call()["args"])
        self.assertIn("-allowProvisioningDeviceRegistration", self.xcode_call()["args"])

    def test_local_build_cannot_request_provisioning(self):
        self.assertNotEqual(self.invoke("build", "--allow-provisioning").returncode, 0)
        self.assertNotIn("xcodebuild", [row["tool"] for row in self.records()])

    def test_regular_tests_strip_both_forms_of_real_keychain_authorization(self):
        for key in GATE_KEYS + ["TEST_RUNNER_" + key for key in GATE_KEYS]:
            self.environment[key] = "authorized"
        result = self.invoke("test")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.xcode_call()["qa"], {})
        self.assertEqual(self.xcode_call()["args"][-1], "test")

    def test_tests_forward_phase1_log_dir_into_test_runner(self):
        result = self.invoke("test")
        self.assertEqual(result.returncode, 0, result.stderr)
        forwarded = [item for item in self.xcode_call()["args"]
                     if item.startswith("TEST_RUNNER_AREACHAIN_PHASE1_LOG_DIR=")]
        self.assertEqual(len(forwarded), 1)
        self.assertTrue(forwarded[0].endswith("/phase1-logs"))
        entitlements = [item for item in self.xcode_call()["args"]
                        if item.startswith("CODE_SIGN_ENTITLEMENTS=")]
        self.assertEqual(entitlements, ["CODE_SIGN_ENTITLEMENTS=AreaChain/App/AreaChainTesting.entitlements"])
        self.assertIn("ENABLE_APP_SANDBOX=NO", self.xcode_call()["args"])

    def test_test_filters_are_forwarded_as_individual_arguments(self):
        result = self.invoke("test", "--only-testing", "AreaChainTests/PrivacyVaultTests",
                             "--only-testing", "AreaChainTests/SystemVaultIntegrationTests")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("-only-testing:AreaChainTests/PrivacyVaultTests", self.xcode_call()["args"])
        self.assertIn("-only-testing:AreaChainTests/SystemVaultIntegrationTests", self.xcode_call()["args"])

    def test_keep_front_is_only_accepted_for_qa(self):
        for arguments in (("test", "--keep-front"), ("build", "--keep-front"), ("qa-compile", "--keep-front"),
                          ("test", "--no-keep-front")):
            with self.subTest(arguments=arguments):
                result = self.invoke(*arguments)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("仅用于 qa", result.stderr)
                self.assertEqual(self.records(), [])

    def test_qa_turns_keep_front_on_by_default_and_off_for_background_suites(self):
        suites = self.root / "AreaChainTests/Features"
        suites.mkdir(parents=True)
        (suites / "QuietTests.swift").write_text(
            "@Suite(.serialized, .tags(.backgroundWindow)) @MainActor struct QuietTests {\n  @Test func a() {}\n}\n",
            encoding="utf-8")
        cases = [((), "开启"), (("--only-testing", "AreaChainTests/LoudTests"), "开启"),
                 (("--only-testing", "AreaChainTests/QuietTests"), "关闭"),
                 (("--no-keep-front", "--only-testing", "AreaChainTests/LoudTests"), "关闭"),
                 (("--keep-front", "--only-testing", "AreaChainTests/QuietTests"), "开启")]
        for arguments, state in cases:
            with self.subTest(arguments=arguments):
                result = self.invoke("qa", *arguments)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f"前台守护：{state}", result.stderr)

    def test_skip_testing_is_forwarded_for_split_runs(self):
        result = self.invoke("test", "--skip-testing", "AreaChainTests/UnifiedSearchOriginalPageTests")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("-skip-testing:AreaChainTests/UnifiedSearchOriginalPageTests", self.xcode_call()["args"])

    def test_unsafe_or_ambiguous_commands_stop_before_tools(self):
        for arguments in (("install",), ("test", "--allow-provisioning"),
                          ("release", "--configuration", "Debug"), ("check-signing", "--configuration", "Other"),
                          ("build", "--only-testing", "AreaChainTests"), ("build", "--skip-testing", "AreaChainTests"),
                          ("build", "--unknown")):
            with self.subTest(arguments=arguments):
                result = self.invoke(*arguments)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.records(), [])

    def test_only_testing_without_subcommand_infers_test(self):
        result = self.invoke("--only-testing", "AreaChainTests/DayBoardLogicTests")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.xcode_call()["args"][-1], "test")
        self.assertIn("-only-testing:AreaChainTests/DayBoardLogicTests", self.xcode_call()["args"])

    def test_no_wait_exits_immediately_when_lock_held(self):
        import fcntl
        lock_file = self.root / "build/.build.lock"
        lock_file.parent.mkdir(parents=True, exist_ok=True)
        fd = open(lock_file, "a+")
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            result = self.invoke("build", "--no-wait")
            self.assertEqual(result.returncode, 3)
            self.assertIn("--no-wait", result.stderr)
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            fd.close()

    def test_lock_waits_for_holder_and_succeeds(self):
        import fcntl, time, threading
        lock_file = self.root / "build/.build.lock"
        lock_file.parent.mkdir(parents=True, exist_ok=True)
        fd = open(lock_file, "a+")
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)

        def release_later():
            time.sleep(0.5)
            fcntl.flock(fd, fcntl.LOCK_UN)
            fd.close()

        threading.Thread(target=release_later).start()
        result = self.invoke("build")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("排队等待", result.stderr)
        self.assertEqual(self.xcode_call()["args"][-1], "build")


if __name__ == "__main__":
    unittest.main()
