"""共享包门禁的显式存储探索阶段；无独立 CLI，不使用真实资料库。"""

import hashlib
import json
import math
import platform
import shutil
from pathlib import Path
import subprocess
import tempfile
import time
import uuid


SCALES = (10, 100, 1000, 10000, 100000)
MAX_EVENT_BYTES = 1024 * 1024
HARD_SECONDS = 180
REQUESTED_BUSY_MILLISECONDS = 3000
FAILURE_CATEGORIES = {"invalidBusyMilliseconds", "writerSettingsMismatch", "casBusy", "unexpectedCASOutcome",
                      "invalidLocation", "unsupportedStore", "wrongLibrary", "missingObject", "duplicateIdentity",
                      "staleRevision", "invalidOccurrence", "corruptRecord", "busy", "unavailable", "probeFailure"}
PHASE_SAMPLES = {"initialConstructorNewStore": 1, "seedViaRealPorts": 1,
                 "warmDocumentReadFreshContext": 5, "warmTaskDefinitionRead": 5, "warmOccurrenceRead": 5,
                 "changedDocumentViaRealPort": 5, "noChangeViaRealPort": 5, "staleRejectedViaRealPort": 5,
                 "secondConnectionConstructor": 1, "twoWriterCASIncludingVerification": 1,
                 "reopenConstructorOnlyOSCacheRetained": 5}
PHASES = tuple(PHASE_SAMPLES)


def invoke(command, request, output_path, error_path, timeout=HARD_SECONDS):
    """只清理本次 Popen；结束并回收子进程后调用方才可清理临时数据库。"""
    start = time.monotonic()
    with output_path.open("wb") as output, error_path.open("wb") as errors:
        process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=output, stderr=errors)
        timed_out = False
        try:
            try:
                process.communicate(json.dumps(request).encode() + b"\n", timeout=timeout)
            except subprocess.TimeoutExpired:
                timed_out = True
                process.kill()
                process.communicate()
        except BaseException:
            if process.poll() is None:
                process.kill()
                process.communicate()
            raise
    return {"pid": process.pid, "exitCode": process.returncode, "timedOut": timed_out,
            "elapsedSeconds": time.monotonic() - start}


def request_for(engine, scale, root, journal="wal", configuration="debug"):
    identity = "00000000-0000-4000-8000-000000000001"
    return {"format": 1, "root": str(root), "library": identity, "task": identity,
            "occurrence": identity, "expectedRevision": identity, "newRevision": identity,
            "command": "complete", "mode": "storageExperiment", "busyMilliseconds": REQUESTED_BUSY_MILLISECONDS,
            "factSeconds": 500, "experiment": {"engine": engine, "scale": scale, "samples": 5, "seed": 7341,
                                            "journal": journal, "build": configuration}}


def assess(path, invocation, engine, scale, journal="wal", configuration="debug"):
    with path.open("rb") as stream:
        return assess_stream(stream, invocation, engine, scale, journal, configuration)


def validate_frame(frame, invocation, engine, scale, journal, configuration):
    evidence = frame.get("experiment", {})
    if frame.get("pid") != invocation["pid"] or evidence.get("engine") != engine or evidence.get("requested") != scale:
        raise ValueError("实验事件 PID、引擎或规模与本次请求不符。")
    expected = {"requestedJournal": journal, "requestedBuild": configuration, "actualBuild": configuration,
                "requestedBusyMilliseconds": REQUESTED_BUSY_MILLISECONDS}
    if any(evidence.get(key) != value for key, value in expected.items()):
        raise ValueError("实验请求或实际构建配置不符。")
    early = evidence.get("phase") in ("start", "generateAndEncodeInput", "initialConstructorNewStore")
    if evidence.get("actualJournal") != journal and not (early and frame.get("event") != "operationFinished" and evidence.get("actualJournal") is None):
        raise ValueError("实验实际journal不符或缺失。")
    validate_writer_settings(frame, evidence, engine, journal, early)
    completed = evidence.get("completed")
    if type(completed) is not int or not 0 <= completed <= scale:
        raise ValueError("实验进度计数越界。")
    values = evidence.get("seconds", [])
    if not isinstance(values, list) or len(values) > 5 or any(type(value) not in (int, float) or not math.isfinite(value) or value < 0 for value in values):
        raise ValueError("实验原始样本无效或超出有界数量。")
    return evidence


def validate_writer_settings(frame, evidence, engine, journal, early):
    applicability = evidence.get("writerSettingsApplicability")
    first, second = evidence.get("actualWriterSettings"), evidence.get("secondWriterSettings")
    if engine == "coreData":
        if applicability != "notApplicable" or first is not None or second is not None:
            raise ValueError("CoreData不能冒称消费或观察写连接busy设置。")
        return
    if applicability not in ("pending", "observed"):
        raise ValueError("缺少GRDB写连接设置观察范围。")
    if evidence.get("status") == "failed":
        return  # 失败终态可以如实携带不匹配的实际值，但绝不计为complete。
    if early and frame.get("event") != "operationFinished" and applicability == "pending" and first is None:
        return
    expected = {"busyMilliseconds": REQUESTED_BUSY_MILLISECONDS, "journal": journal,
                "synchronous": 2, "foreignKeys": True, "observation": "ownedQueueReadOnlyValueSnapshot"}
    if applicability != "observed" or not settings_match(first, expected):
        raise ValueError("GRDB实际写连接设置与请求不符。")
    require_second = evidence.get("phase") in ("twoWriterCASIncludingVerification", "reopenConstructorOnlyOSCacheRetained", "complete") or (
        evidence.get("phase") == "secondConnectionConstructor" and frame.get("event") == "operationFinished")
    if (require_second and second is None) or (second is not None and not settings_match(second, expected)):
        raise ValueError("第二写连接实际设置与请求不符。")


def settings_match(settings, expected):
    return isinstance(settings, dict) and settings.get("foreignKeys") is True and all(settings.get(k) == v for k, v in expected.items())


def assess_stream(stream, invocation, engine, scale, journal, configuration):
    last, partial, samples, event_count = None, False, {}, 0
    while True:
        line = stream.readline(MAX_EVENT_BYTES + 1)
        if not line:
            break
        if len(line) > MAX_EVENT_BYTES:
            raise ValueError("实验单事件超过有界解析上限。")
        if not line.endswith(b"\n") and invocation["timedOut"]:
            partial = True
            continue
        if not line.endswith(b"\n"):
            raise ValueError("实验记录缺少完整行终止。")
        frame = json.loads(line)
        evidence = validate_frame(frame, invocation, engine, scale, journal, configuration)
        if last and last.get("event") == "experimentResult":
            raise ValueError("实验终态之后还有事件。")
        if frame.get("event") == "operationFinished" and evidence.get("phase") in PHASES:
            samples[evidence["phase"]] = evidence.get("seconds", [])
        last = frame
        event_count += 1
    failed_terminal = last and last.get("event") == "experimentResult" and last["experiment"].get("status") == "failed"
    if invocation["timedOut"] and not failed_terminal:
        return "warning", {"outcome": "hardDeadline", "lastEvent": last,
                           "trailingPartialLine": partial}
    return assess_terminal(last, samples, event_count, invocation, scale)


def assess_terminal(last, samples, event_count, invocation, scale):
    if not last or last.get("event") != "experimentResult":
        raise ValueError("实验进程未提供有效终态；退出成功本身不是测量完成。")
    result = last["experiment"]
    if result.get("status") == "failed":
        category = result.get("failureCategory", "")
        if invocation["exitCode"] == 0 or not isinstance(category, str) or category not in FAILURE_CATEGORIES:
            raise ValueError("failed终态缺少闭合错误类别或没有非零退出。")
        return "failed", {"outcome": "experimentFailure", "result": result, "samples": samples, "eventCount": event_count}
    if invocation["exitCode"] != 0:
        raise ValueError("非零退出不能证明实验完成。")
    if result.get("status") == "limited" and result.get("limitReason"):
        return "warning", {"outcome": "softLimit", "result": result}
    if result.get("status") != "passed" or result.get("phase") != "complete" or result.get("completed") != scale:
        raise ValueError("实验未达到请求规模或未完成全部阶段。")
    fingerprint = result.get("generatedFingerprint", "")
    if (result.get("corpusStrategy") != "indexRegeneratedTwoPassV1" or result.get("generated") != scale or
            len(fingerprint) != 64 or any(c not in "0123456789abcdef" for c in fingerprint) or
            result.get("seededFingerprint") != fingerprint or result.get("seededPayloadBytes") != result.get("payloadBytes")):
        raise ValueError("两遍生成的指纹/数量/实际编码字节不一致。")
    runtime = result.get("runtime", {})
    expected_observation = ("independentReadOnlyGRDBConnection" if result["engine"] == "grdb" else "CoreDataInternalEngineUnknown")
    if runtime.get("observation") != expected_observation:
        raise ValueError("缺失或错误的引擎身份观察范围。")
    tasks = (scale + 1) // 2
    expected = {"documents": scale, "tasks": tasks, "records": scale - tasks, "occurrences": tasks,
                "blocks": 6 * scale, "tables": scale, "cells": 4 * scale, "references": 2 * scale,
                "seedAPICalls": tasks + scale}
    if any(result.get(key) != value for key, value in expected.items()) or result.get("payloadBytes", 0) <= 0:
        raise ValueError("实验实际对象计数或载荷清单不符。")
    if set(samples) != set(PHASES) or any(len(values) != PHASE_SAMPLES[phase] or any(not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0
                                      for value in values) for phase, values in samples.items()):
        raise ValueError("实验阶段或原始样本未完整到达。")
    return "passed", {"outcome": "complete", "result": result, "samples": samples, "eventCount": event_count}


def public_hardware():
    values = {}
    for key in ("hw.model", "hw.memsize", "hw.physicalcpu", "hw.logicalcpu", "machdep.cpu.brand_string"):
        try:
            result = subprocess.run(["sysctl", "-n", key], capture_output=True, text=True, timeout=5, check=False)
            values[key] = result.stdout.strip() if result.returncode == 0 else None
        except (OSError, subprocess.TimeoutExpired):
            values[key] = None
    return values


def observation(command):
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=5, check=False)
        return {"command": command, "exitCode": result.returncode, "output": (result.stdout + result.stderr)[:8192]}
    except (OSError, subprocess.TimeoutExpired) as error:
        return {"command": command, "unavailable": type(error).__name__}


def validate_options(scale, engine, journal):
    if scale not in SCALES or engine not in ("all", "grdb", "coreData") or journal not in ("wal", "delete"):
        return "未知探索规模/引擎/journal。"
    if journal == "delete" and engine != "grdb":
        return "DELETE探索只允许显式GRDB；CoreData固定读路径不兼容。"
    if scale >= 10000 and engine != "grdb":
        return "大档本轮仅允许显式GRDB，不执行CoreData大档。"
    return None


def run(root, binary, scale, source_digest, make_gate, configuration="debug", engine="all", journal="wal", linked_libraries=None):
    error = validate_options(scale, engine, journal)
    if error or configuration not in ("debug", "release"):
        return make_gate("storage-experiment", "failed", error or "未知构建配置。")
    directory = root / "build/storage-experiments" / str(uuid.uuid4())
    directory.mkdir(parents=True)
    manifest = {"schemaVersion": 1, "configuration": configuration, "selectedEngine": engine, "journal": journal,
                "requestedBusyMilliseconds": REQUESTED_BUSY_MILLISECONDS, "grdbBusyProfile": "notApplicable" if engine == "coreData" else "explicitRequest3000V1",
                "linkedLibraries": linked_libraries, "freeBytesBeforeRuns": shutil.disk_usage(root).free, "sourceDigest": source_digest,
                "binarySha256": hashlib.sha256(binary.read_bytes()).hexdigest(), "scale": scale,
                "hardDeadlineSeconds": HARD_SECONDS, "operationBudget": "soft after synchronous return",
                "architecture": platform.machine(), "macOS": platform.mac_ver()[0], "hardware": public_hardware(),
                "thermalObservation": observation(["pmset", "-g", "therm"]),
                "toolchain": {"swift": observation(["swift", "--version"]),
                              "xcode": observation(["xcodebuild", "-version"]),
                              "sdk": observation(["xcrun", "--show-sdk-version"])},
                "startedAtUnixSeconds": time.time(), "runs": []}
    status = "passed"
    for engine_name in (("grdb", "coreData") if engine == "all" else (engine,)):
        output, errors = directory / f"{engine_name}.jsonl", directory / f"{engine_name}.stderr.log"
        record = {"engine": engine_name, "eventsPath": str(output), "stderrPath": str(errors)}
        with tempfile.TemporaryDirectory(prefix="AreaChain-StorageScale-") as temporary:
            record["freeBytesBeforeTemporaryRun"] = shutil.disk_usage(temporary).free
            request = request_for(engine_name, scale, Path(temporary), journal, configuration)
            (directory / f"{engine_name}.request.json").write_text(json.dumps(request, indent=2) + "\n")
            record.update(invoke([str(binary)], request, output, errors))
            try:
                outcome, evidence = assess(output, record, engine_name, scale, journal, configuration)
                record.update(status=outcome, evidence=evidence)
                if outcome == "failed":
                    status = "failed"
                elif outcome == "warning" and status == "passed":
                    status = "warning"
            except (OSError, ValueError, KeyError, TypeError) as error:
                record.update(status="failed", reason=str(error)); status = "failed"
        record["temporaryRootRemovedAfterReap"] = not Path(temporary).exists()
        record["freeBytesAfterReap"] = shutil.disk_usage(root).free
        record["thermalObservationAfterReap"] = observation(["pmset", "-g", "therm"])
        manifest["runs"].append(record)
        (directory / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    result = make_gate("storage-experiment", status,
                       f"显式 {configuration}/{engine}/{journal} 探索规模 {scale}；原始阶段与失败保留在 {directory}；不是产品 SLA 或最终选型验收。")
    result["experiment"] = manifest
    result["artifactDirectory"] = str(directory)
    return result
