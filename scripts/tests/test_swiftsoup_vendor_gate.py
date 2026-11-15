"""固定SwiftSoup来源与App消费者门禁的临时反例，不运行Xcode。"""

from contextlib import ExitStack
import hashlib
import json
from pathlib import Path
import sys
import subprocess
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import quality_gate as quality
import swift_test_scope as scope
import swiftsoup_vendor_gate as vendor


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


class SwiftSoupVendorGateTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="areachain-vendor-gate-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.base = self.root / vendor.DIRECTORY
        original = {"Sources/ParseErrorList.swift": digest("original list"), "Sources/Parser.swift": digest("original parser"),
                    "Sources/Node.swift": digest("original node"), "LICENSE": digest("MIT synthetic"), "Package.swift": digest("upstream manifest")}
        self.patches = {"Sources/ParseErrorList.swift": digest("patched list"), "Sources/Parser.swift": digest("patched parser")}
        self.packaging = {"Package.swift": digest("library manifest"), "PATCHES.md": digest("diagnostic bridge")}
        self.metadata = {"repository": "https://github.com/scinfu/SwiftSoup.git", "tag": "2.14.3",
                         "revision": "e7f85f4d3dd91ca9a1e94d3328aa1ed5120a8c0f", "license": "MIT", "patchVersion": "areachain-diagnostics-1",
                         "upstreamSHA256": original, "modifiedSourceFiles": list(self.patches), "patchedSHA256": self.patches.copy()}
        for path, text in {"Sources/ParseErrorList.swift": "patched list", "Sources/Parser.swift": "patched parser",
                           "Sources/Node.swift": "original node", "LICENSE": "MIT synthetic", "UPSTREAM-Package.txt": "upstream manifest",
                           "Package.swift": "library manifest", "PATCHES.md": "diagnostic bridge"}.items():
            self.write(vendor.DIRECTORY + "/" + path, text)
        self.save_metadata()
        stack = ExitStack()
        self.addCleanup(stack.close)
        stack.enter_context(patch.object(vendor, "UPSTREAM_MAP_SHA256", vendor.map_digest(original)))
        stack.enter_context(patch.object(vendor, "PATCHED_SHA256", self.patches.copy()))
        stack.enter_context(patch.object(vendor, "PACKAGING_SHA256", self.packaging.copy()))

    def write(self, path, text):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text, encoding="utf-8")
        return file

    def save_metadata(self):
        self.write(vendor.DIRECTORY + "/UPSTREAM.json", json.dumps(self.metadata))

    def check(self):
        return vendor.check(self.root, [vendor.DIRECTORY + "/UPSTREAM.json"], quality.gate)

    def consumer(self):
        self.write("AreaChainTests/Services/CoreClipboardRichDecoderTests.swift",
                   "@Suite struct CoreClipboardRichDecoderTests { @Test func actual() { _ = CoreClipboardRichDecoder.self } }\n")

    def test_exact_source_patch_license_and_packaging_pass(self):
        self.assertEqual(self.check()["status"], "passed")

    def test_source_tamper_cannot_be_hidden_by_changing_the_upstream_metadata(self):
        self.write(vendor.DIRECTORY + "/Sources/Node.swift", "changed source")
        self.metadata["upstreamSHA256"]["Sources/Node.swift"] = digest("changed source")
        self.save_metadata()
        self.assertEqual(self.check()["status"], "failed")

    def test_patch_tamper_cannot_be_hidden_by_changing_the_patch_metadata(self):
        self.write(vendor.DIRECTORY + "/Sources/Parser.swift", "changed patch")
        self.metadata["patchedSHA256"]["Sources/Parser.swift"] = digest("changed patch")
        self.save_metadata()
        self.assertEqual(self.check()["status"], "failed")

    def test_unregistered_missing_linked_and_wrong_version_inputs_fail(self):
        extra = self.write(vendor.DIRECTORY + "/Sources/Own.swift", "own source")
        self.assertEqual(self.check()["status"], "failed")
        extra.unlink()
        node = self.base / "Sources/Node.swift"
        node.unlink()
        self.assertEqual(self.check()["status"], "failed")
        target = self.write("outside.swift", "original node")
        node.symlink_to(target)
        self.assertEqual(self.check()["status"], "failed")
        node.unlink()
        node.write_text("original node")
        self.metadata["tag"] = "2.14.4"
        self.save_metadata()
        self.assertEqual(self.check()["status"], "failed")

    def test_missing_fixed_vendor_directory_cannot_be_exempt(self):
        result = vendor.check(self.root / "missing", [vendor.DIRECTORY + "/LICENSE"], quality.gate)
        self.assertEqual(result["status"], "failed")

    def test_vendor_source_and_metadata_select_swift_and_app_even_mixed_with_package(self):
        for path in [vendor.DIRECTORY + "/Sources/Node.swift", vendor.DIRECTORY + "/LICENSE", vendor.DIRECTORY + "/UPSTREAM.json"]:
            self.assertEqual(quality.infer_profile([path], self.root), "swift")
            package, app, _ = quality.package_scope(self.root, [path, "Packages/AreaChainCore/Sources/Domain/Rule.swift"], "swift", [])
            self.assertTrue(package)
            self.assertTrue(app)

    def test_vendor_routes_non_swift_metadata_to_actual_decoder_suite(self):
        self.consumer()
        for path in [vendor.DIRECTORY + "/Sources/Node.swift", vendor.DIRECTORY + "/LICENSE", vendor.DIRECTORY + "/UPSTREAM.json"]:
            plan = scope.plan_swift_tests(self.root, [path])
            self.assertEqual(plan["filters"], ["AreaChainTests/CoreClipboardRichDecoderTests"])
            self.assertEqual(plan["unresolved"], [])

    def test_vendor_only_auto_profile_reaches_build_and_real_decoder_command(self):
        self.consumer()
        with patch.object(quality, "changed_files", return_value=[vendor.DIRECTORY + "/UPSTREAM.json"]), \
             patch.object(quality, "run_command", return_value=(0, "", "", 0.1)) as run, \
             patch.object(quality, "run_swiftlint", return_value=quality.gate("swiftlint", "skipped")), \
             patch.object(quality, "run_workflow_check", return_value=quality.gate("workflow", "passed")), \
             patch.object(quality, "run_python_tests", return_value=quality.gate("python-tests", "passed")):
            quality.run_profile(self.root, "auto")
        commands = [call.args[0] for call in run.call_args_list]
        self.assertIn(["./scripts/build.sh", "build"], commands)
        self.assertIn(["./scripts/build.sh", "qa", "--keep-front", "--only-testing", "AreaChainTests/CoreClipboardRichDecoderTests"], commands)

    def test_explicit_only_testing_cannot_remove_required_decoder(self):
        self.consumer()
        with patch.object(quality, "run_command", return_value=(0, "", "", 0.1)) as run:
            quality.swift_test_checks(self.root, [vendor.DIRECTORY + "/LICENSE"], "swift", ["AreaChainTests/FooTests"])
        self.assertIn("AreaChainTests/CoreClipboardRichDecoderTests", run.call_args.args[0])

    def test_missing_required_decoder_blocks_without_running_any_fake_suite(self):
        with patch.object(quality, "run_command") as run:
            checks = quality.swift_test_checks(self.root, [vendor.DIRECTORY + "/LICENSE"], "swift", ["AreaChainTests/FooTests"])
        self.assertEqual(checks[0]["status"], "blocked")
        run.assert_not_called()

    def test_plan_explicit_scope_includes_the_same_required_decoder(self):
        self.consumer()
        result = quality.plan_report(self.root, [vendor.DIRECTORY + "/LICENSE"], "swift", ["AreaChainTests/FooTests"])
        self.assertEqual(result["status"], "passed")
        self.assertIn("AreaChainTests/CoreClipboardRichDecoderTests", result["issues"])
        self.assertIn("AreaChainTests/FooTests", result["issues"])

    def test_plan_missing_required_decoder_is_blocked_like_execution(self):
        result = quality.plan_report(self.root, [vendor.DIRECTORY + "/LICENSE"], "swift", ["AreaChainTests/FooTests"])
        self.assertEqual(result["status"], "blocked")

    def git(self, *arguments):
        subprocess.run(["git", *arguments], cwd=self.root, check=True, capture_output=True)

    def test_verified_upstream_whitespace_untracked_and_staged_only(self):
        node = vendor.DIRECTORY + "/Sources/Node.swift"
        self.write(node, "original node \n")
        self.metadata["upstreamSHA256"]["Sources/Node.swift"] = digest("original node \n")
        self.save_metadata()
        with patch.object(vendor, "UPSTREAM_MAP_SHA256", vendor.map_digest(self.metadata["upstreamSHA256"])):
            self.git("init", "-q")
            self.write("seed.txt", "seed\n")
            self.git("add", "seed.txt")
            self.git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "seed")
            self.assertEqual(quality.run_diff_check(self.root, [node])["status"], "passed")
            self.git("add", vendor.DIRECTORY)
            self.assertEqual(quality.run_diff_check(self.root, [node])["status"], "passed")
            for own in ["AreaChain/Own.swift", "ThirdParty/SwiftSoupExtra/Own.swift", vendor.DIRECTORY + "/PATCHES.md"]:
                original = (self.root / own).read_bytes() if (self.root / own).exists() else None
                self.write(own, "own \n")
                self.assertEqual(quality.run_diff_check(self.root, [node, own])["status"], "failed")
                self.git("add", own)
                self.assertEqual(quality.run_diff_check(self.root, [node, own])["status"], "failed")
                self.git("reset", "-q", "--", own)
                if original is None:
                    (self.root / own).unlink()
                else:
                    (self.root / own).write_bytes(original)

    def test_tampered_source_and_metadata_never_receive_whitespace_exemption(self):
        node = vendor.DIRECTORY + "/Sources/Node.swift"
        self.write(node, "changed \n")
        self.metadata["upstreamSHA256"]["Sources/Node.swift"] = digest("changed \n")
        self.save_metadata()
        self.assertEqual(vendor.verified_sources(self.root, quality.gate), set())
        self.assertEqual(len(quality.trailing_whitespace_issues(self.root, [node])), 1)

    def test_format_exemption_is_exact_and_keeps_nearby_and_first_party_lint(self):
        paths = [vendor.DIRECTORY + "/Sources/Node.swift", "ThirdParty/SwiftSoupExtra/Own.swift", "AreaChain/Services/Own.swift"]
        for path in paths[1:]:
            self.write(path, "struct Own {}\n")
        with patch.object(quality.shutil, "which", return_value="/usr/bin/swiftlint"), \
             patch.object(quality, "run_command", return_value=(0, "", "", 0.1)) as run:
            result = quality.run_swiftlint(self.root, paths, strict=True)
        self.assertEqual(result["status"], "passed")
        self.assertNotIn(paths[0], run.call_args.args[0])
        for path in paths[1:]:
            self.assertIn(path, run.call_args.args[0])
        for path in [paths[0], vendor.DIRECTORY + "/UPSTREAM.json"]:
            with patch.object(quality.shutil, "which", return_value="/usr/bin/swiftlint"), patch.object(quality, "run_command") as run:
                self.assertEqual(quality.run_swiftlint(self.root, [path], strict=True)["status"], "skipped")
                run.assert_not_called()

    def test_comment_exemption_keeps_first_party_tracking_and_source_verification(self):
        self.write("AreaChain/Services/Own.swift", "// TO" + "DO own\n")
        check = quality.run_comment_check(self.root, [vendor.DIRECTORY + "/Sources/Node.swift", "AreaChain/Services/Own.swift"])
        self.assertEqual(check["status"], "warning")
        self.assertEqual(len(check["issues"]), 1)
        self.assertTrue(check["issues"][0]["file"].endswith("AreaChain/Services/Own.swift"))
        self.write(vendor.DIRECTORY + "/Sources/Node.swift", "// TO" + "DO changed upstream\n")
        self.assertEqual(self.check()["status"], "failed")


if __name__ == "__main__":
    unittest.main()
