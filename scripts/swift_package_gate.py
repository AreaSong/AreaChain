"""共享包的门禁实现；只由 quality_gate 调度，不提供平行执行入口。"""

from contextlib import contextmanager
import fcntl
import hashlib
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
import time

import storage_experiment_gate


PACKAGE = "Packages/AreaChainCore"
TARGET = "AreaChainCoreTests"
IGNORED = {".build", ".swiftpm", "build", "__pycache__"}
GATE_SOURCES = ("scripts/quality_gate.py", "scripts/swift_package_gate.py",
                "scripts/swift_test_scope.py", "scripts/check_workflow.py", "scripts/storage_experiment_gate.py", ".swiftlint.yml")


def package_path(path):
    return path.startswith(PACKAGE + "/") and not (set(Path(path).parts) & IGNORED)


def snapshot(root):
    """将文件集合与内容同时绑定；新建、删除或越界链接都不能沿用旧证据。"""
    package = root / PACKAGE
    if not package.is_dir() or not (package / "Package.swift").is_file():
        raise ValueError("共享包目录或 Package.swift 不存在。")
    if not (package / "Package.resolved").is_file():
        raise ValueError("共享包缺少已冻结的 Package.resolved；先按授权解析并审查依赖，再运行最终门禁。")
    files = [p for p in package.rglob("*") if p.is_file()
             and not (set(p.relative_to(package).parts) & IGNORED)]
    files.extend(root / name for name in GATE_SOURCES if (root / name).is_file())
    state = {}
    for path in sorted(files):
        if not path.resolve().is_relative_to(root.resolve()):
            raise ValueError(f"源码通过符号链接越出仓库：{path}")
        state[path.relative_to(root).as_posix()] = hashlib.sha256(path.read_bytes()).hexdigest()
    return state


def fingerprint(state):
    text = "\n".join(f"{path}:{digest}" for path, digest in sorted(state.items()))
    return hashlib.sha256(text.encode()).hexdigest()


@contextmanager
def build_lock(root, timeout=900):
    """与 build.sh 使用同一路径的 flock；不删除或换锁，也不无限续等。"""
    path = root / "build/.build.lock"
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a+") as handle:
        deadline = time.monotonic() + timeout
        while True:
            try:
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise TimeoutError("等待 build/.build.lock 超时；本轮包检查未运行。")
                time.sleep(0.5)
        try:
            yield
        finally:
            fcntl.flock(handle, fcntl.LOCK_UN)


def discovered_tests(output):
    pattern = re.compile(rf"^{TARGET}\.[^\s/]+/[^\s]+$", re.M)
    return sorted(set(pattern.findall(output)))


def execution_records(output):
    """按 XCTest 逐例终态取证；不将旁路 Swift Testing 的零例汇总算成执行。"""
    mac = re.findall(rf"^Test Case '-\[({TARGET}\.\w+) (\w+)\]' (passed|failed|skipped)\b", output, re.M)
    other = re.findall(r"^Test Case '(\w+)\.(\w+)' (passed|failed|skipped)\b", output, re.M)
    return [(f"{suite}/{method}", status) for suite, method, status in mac] + [
        (f"{TARGET}.{suite}/{method}", status) for suite, method, status in other]


def command_check(make_gate, runner, root, name, command):
    code, stdout, stderr, duration = runner(command, root, 900)
    status = "passed" if code == 0 else ("blocked" if code in (124, 126, 127) else "failed")
    detail = "\n".join((stdout + "\n" + stderr).strip().splitlines()[-16:])
    return make_gate(name, status, detail, command, duration=duration), stdout


def compile_contract_check(root, runner, make_gate, options):
    """先证明可用环境，再把明确的类型不匹配与编译失败区分。"""
    locate = ["swift", "build", *options, "--show-bin-path"]
    check, output = command_check(make_gate, runner, root, "package-type-contracts", locate)
    if check["status"] != "passed":
        return check
    modules = Path(output.strip()) / "Modules"
    configuration = options[options.index("--configuration") + 1] if "--configuration" in options else "debug"
    if modules.parent.name != configuration or modules.resolve().parent.name != configuration or not modules.resolve().is_relative_to((root / "build/AreaChainCore").resolve()):
        return make_gate("package-type-contracts", "blocked", "构建模块路径不在隔离 scratch 目录。", locate)
    commands, details = [locate], []
    fixtures = root / PACKAGE / "Tests/AreaChainCoreTests/CompileFixtures"
    for name in ("Valid", "IdentityMismatch", "RevisionMismatch", "InvocationMismatch"):
        path = fixtures / f"{name}.swift.fixture"
        if not path.is_file():
            return make_gate("package-type-contracts", "blocked", f"缺少编译契约夹具：{path}", commands)
        with tempfile.TemporaryDirectory(prefix="compile-fixture-", dir=root / "build/AreaChainCore") as directory:
            source = Path(directory) / f"{name}.swift"
            shutil.copyfile(path, source)
            command = ["swiftc", "-typecheck", "-I", str(modules), str(source)]
            code, stdout, stderr, duration = runner(command, root, 900)
        commands.append(command)
        mismatch = re.search(r"cannot (?:convert|assign) value of type|conflicting arguments to generic parameter",
                             stdout + stderr)
        valid = code == 0 if name == "Valid" else code == 1 and mismatch is not None
        details.append(f"{name} 退出码 {code}（{'符合' if valid else '不符合'}预期）")
        if not valid:
            status = "blocked" if code in (124, 126, 127) else "failed"
            return make_gate("package-type-contracts", status, "\n".join(details) + "\n" + stdout + stderr,
                             commands, duration=duration)
    return make_gate("package-type-contracts", "passed", "\n".join(details), commands)


def process_helper_check(root, runner, make_gate, options):
    product = "TaskStoreProcessProbe"
    if not (root / PACKAGE / "Sources" / product).is_dir():
        return None
    if sys.platform != "darwin":
        return make_gate("package-process-helper", "skipped", "进程探针仅在 macOS 验证；本机不构建或启动。")
    build = ["swift", "build", *options, "--product", product]
    check, _ = command_check(make_gate, runner, root, "package-process-helper", build)
    if check["status"] != "passed":
        return check
    locate = ["swift", "build", *options, "--show-bin-path"]
    located, output = command_check(make_gate, runner, root, "package-process-helper", locate)
    located["command"] = [build, locate]
    if located["status"] != "passed":
        return located
    binary = Path(output.strip()) / product
    scratch = (root / "build/AreaChainCore").resolve()
    configuration = options[options.index("--configuration") + 1] if "--configuration" in options else "debug"
    if binary.parent.name != configuration or binary.resolve().parent.name != configuration or not binary.resolve().is_relative_to(scratch) or not binary.is_file() or not os.access(binary, os.X_OK):
        return make_gate("package-process-helper", "blocked", "探针缺失、不可执行或越出本轮隔离 scratch。", [build, locate])
    linkage = ["otool", "-L", str(binary)]
    linked, output = command_check(make_gate, runner, root, "package-process-helper", linkage)
    linked["command"] = [build, locate, linkage]
    linked["binaryPath"] = str(binary)
    linked["binarySha256"] = hashlib.sha256(binary.read_bytes()).hexdigest()
    linked["linkedLibraries"] = output.strip()
    linked["detail"] = "已预构建隔离探针并记录链接；这不是 XCTest 执行通过。\n" + linked["detail"]
    return linked


def refresh_helper_identity(root, runner, make_gate, helper):
    """test list可能以测试性设置重链接helper；记录真正执行前的同一产物。"""
    binary = Path(helper["binaryPath"])
    if binary.resolve().parent.name != binary.parent.name or not binary.resolve().is_relative_to((root / "build/AreaChainCore").resolve()) or not binary.is_file() or not os.access(binary, os.X_OK):
        helper.update(status="blocked", binaryUnchangedAfterExecution=False, detail="发现后探针缺失、不可执行或越界；测试未到达。")
        return False
    digest = hashlib.sha256(binary.read_bytes()).hexdigest()
    helper["preDiscoveryBinarySha256"] = helper["binarySha256"]
    if digest != helper["binarySha256"]:
        command = ["otool", "-L", str(binary)]
        linked, output = command_check(make_gate, runner, root, "package-process-helper", command)
        helper["command"].append(command)
        if linked["status"] != "passed":
            helper.update(status=linked["status"], detail=linked["detail"])
            return False
        helper["linkedLibraries"] = output.strip()
    helper["binarySha256"] = digest
    helper["binaryIdentityPhase"] = "afterDiscoveryBeforeExecution"
    return True


def verify_helper_identity(root, helper):
    binary = Path(helper["binaryPath"])
    if (not binary.is_file() or not os.access(binary, os.X_OK) or
            not binary.resolve().is_relative_to((root / "build/AreaChainCore").resolve()) or
            binary.resolve().parent.name != binary.parent.name or
            hashlib.sha256(binary.read_bytes()).hexdigest() != helper["binarySha256"]):
        helper.update(status="blocked", binaryUnchangedAfterExecution=False, detail="发现后记录的探针在测试/实验期间改变，本轮身份无效。")
        return False
    helper["binaryUnchangedAfterExecution"] = True
    return True


def test_checks(root, runner, make_gate, options, helper=None):
    discovery, output = command_check(make_gate, runner, root, "package-test-discovery",
                                     ["swift", "test", *options, "list"])
    tests = discovered_tests(output)
    discovery["discoveredTests"] = tests
    discovery["discoveredCount"] = len(tests)
    if discovery["status"] == "passed" and not tests:
        discovery.update(status="failed", detail="测试发现为零，不能证明共享包契约已测试。")
    if discovery["status"] != "passed":
        return [discovery, make_gate("package-tests", "blocked", "测试发现失败，运行阶段未到达。")]
    if helper and helper["status"] == "passed" and not refresh_helper_identity(root, runner, make_gate, helper):
        return [discovery, make_gate("package-tests", "blocked", "发现后探针身份核对失败；测试未到达。")]
    result, output = command_check(make_gate, runner, root, "package-tests",
                                  ["swift", "test", *options, "--skip-build", "--no-parallel"])
    result["executionOutput"] = output
    records = execution_records(output)
    skipped = sum(status == "skipped" for _, status in records)
    failed = sum(status == "failed" for _, status in records)
    result.update(executed=len(records) - skipped, skipped=skipped, failed=failed, testResults=records)
    reached = {identity for identity, _ in records}
    if not records and result["status"] == "passed":
        result["status"] = "blocked"
    elif result["status"] != "blocked" and (skipped or failed or len(records) != len(tests) or reached != set(tests)):
        result["status"] = "failed"
    result["detail"] = (f"发现 {len(tests)}；执行 {len(records) - skipped}；跳过 {skipped}；失败 {failed}；"
                        f"未到达 {len(set(tests) - reached)}。\n" + result["detail"])
    return [discovery, result, compile_contract_check(root, runner, make_gate, options)]


def run_checks(root, runner, make_gate, build_only=False, storage_scale=None, configuration="debug",
               storage_engine="all", storage_journal="wal", storage_scenario="legacy"):
    root = Path(root)
    checks = []
    if configuration not in ("debug", "release"):
        return [make_gate("package-configuration", "failed", "未知共享包构建配置。")]
    try:
        before = snapshot(root)
        with build_lock(root):
            if snapshot(root) != before:
                return [make_gate("package-source-identity", "blocked", "等待锁期间源码改变；需重核范围后再运行。"),
                        make_gate("package-tests", "blocked", "源码身份前置条件失败；测试未到达。")]
            options = ["--package-path", str(root / PACKAGE),
                       "--scratch-path", str(root / "build/AreaChainCore"), "--disable-keychain", "--disable-netrc",
                       "--force-resolved-versions", "--configuration", configuration]
            helper = process_helper_check(root, runner, make_gate, options)
            if helper:
                checks.append(helper)
            if helper and helper["status"] in {"failed", "blocked"}:
                checks.append(make_gate("package-tests", "blocked", "进程探针前置条件失败；测试未到达。"))
            elif build_only:
                check, _ = command_check(make_gate, runner, root, "package-build", ["swift", "build", *options])
                checks.extend([check, make_gate("package-tests", "skipped", "--build-only：未运行共享包测试。")])
            else:
                checks.extend(test_checks(root, runner, make_gate, options, helper=helper))
            if helper and helper["status"] == "passed":
                verify_helper_identity(root, helper)
            if storage_scale is not None:
                if (not helper or helper["status"] != "passed" or
                        any(check["status"] in {"failed", "blocked"} for check in checks)):
                    checks.append(make_gate("storage-experiment", "blocked", "功能门禁或探针前置未通过；实验未到达。"))
                else:
                    checks.append(storage_experiment_gate.run(root, Path(helper["binaryPath"]), storage_scale,
                                                              fingerprint(before), make_gate, configuration=configuration,
                                                              engine=storage_engine, journal=storage_journal, scenario=storage_scenario,
                                                              linked_libraries=helper["linkedLibraries"]))
            if helper and helper["status"] == "passed":
                verify_helper_identity(root, helper)
            unchanged = snapshot(root) == before
            identity = make_gate("package-source-identity", "passed" if unchanged else "blocked",
                                 "申请前、取得锁后与运行后源码一致。" if unchanged else "运行期间源码改变；本轮结果不代表最终源码。")
            identity["configuration"] = configuration
            identity["sourceDigest"] = fingerprint(before)
            identity["sourceFiles"] = before
            checks.append(identity)
    except (OSError, ValueError, TimeoutError) as error:
        checks.append(make_gate("package-source-identity", "blocked", str(error)))
        if not any(check["name"] == "package-tests" for check in checks):
            checks.append(make_gate("package-tests", "blocked", "源码或构建锁前置条件失败；测试未到达。"))
    return checks
