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

MIXED_PHASES = {
    "mixedGenerateAndEncodeInput": 1, "initialConstructorNewStore": 1, "mixedSeedViaRealPorts": 1,
    "mixedOwnTextSearch": 5, "mixedOpenSearchHit": 5,
    "mixedRecentTrashFirstPage": 5, "mixedRecentTrashContinuation": 5, "mixedReadRelationships": 4,
    "mixedReadRecordForEdit": 1, "mixedRecordEdit": 1, "mixedRecordResolve": 1, "mixedRecordNoChange": 1,
    "mixedBusinessHistory": 1, "mixedReopenOSCacheRetained": 4, "mixedIndependentCounts": 2,
}
DISK_RESERVE_BYTES = 8 * 1024**3
STORE_LIMIT_BYTES = 2 * 1024**3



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


def request_for(engine, scale, root, journal="wal", configuration="debug", scenario="legacy"):
    identity = "00000000-0000-4000-8000-000000000001"
    request = {"format": 1, "root": str(root), "library": identity, "task": identity,
            "occurrence": identity, "expectedRevision": identity, "newRevision": identity,
            "command": "complete", "mode": "storageExperiment", "busyMilliseconds": REQUESTED_BUSY_MILLISECONDS,
            "factSeconds": 500, "experiment": {"engine": engine, "scale": scale, "samples": 5, "seed": 7341,
                                            "journal": journal, "build": configuration}}

    if scenario != "legacy":
        request["experiment"]["scenario"] = scenario
    return request


def assess(path, invocation, engine, scale, journal="wal", configuration="debug", scenario="legacy"):
    with path.open("rb") as stream:
        return assess_stream(stream, invocation, engine, scale, journal, configuration, scenario)


def validate_frame(frame, invocation, engine, scale, journal, configuration, scenario="legacy"):
    evidence = frame.get("experiment", {})
    if frame.get("pid") != invocation["pid"] or evidence.get("engine") != engine or evidence.get("requested") != scale:
        raise ValueError("实验事件 PID、引擎或规模与本次请求不符。")
    if evidence.get("scenario", "legacy") != scenario:
        raise ValueError("实验场景与请求不符。")
    expected = {"requestedJournal": journal, "requestedBuild": configuration, "actualBuild": configuration,
                "requestedBusyMilliseconds": REQUESTED_BUSY_MILLISECONDS}
    if any(evidence.get(key) != value for key, value in expected.items()):
        raise ValueError("实验请求或实际构建配置不符。")
    early = evidence.get("phase") in ("start", "generateAndEncodeInput", "mixedGenerateAndEncodeInput", "initialConstructorNewStore")
    if evidence.get("actualJournal") != journal and not (early and evidence.get("actualJournal") is None and
            (frame.get("event") != "operationFinished" or evidence.get("phase") == "mixedGenerateAndEncodeInput")):
        raise ValueError("实验实际journal不符或缺失。")
    validate_writer_settings(frame, evidence, engine, journal, early, scenario)
    completed = evidence.get("completed")
    if type(completed) is not int or not 0 <= completed <= scale:
        raise ValueError("实验进度计数越界。")
    values = evidence.get("seconds", [])
    if not isinstance(values, list) or len(values) > 5 or any(type(value) not in (int, float) or not math.isfinite(value) or value < 0 for value in values):
        raise ValueError("实验原始样本无效或超出有界数量。")
    return evidence


def validate_writer_settings(frame, evidence, engine, journal, early, scenario="legacy"):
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
    if early and applicability == "pending" and first is None and (
            frame.get("event") != "operationFinished" or evidence.get("phase") == "mixedGenerateAndEncodeInput"):
        return
    expected = {"busyMilliseconds": REQUESTED_BUSY_MILLISECONDS, "journal": journal,
                "synchronous": 2, "foreignKeys": True, "observation": "ownedQueueReadOnlyValueSnapshot"}
    if applicability != "observed" or not settings_match(first, expected):
        raise ValueError("GRDB实际写连接设置与请求不符。")
    if scenario == "workspaceMixed":
        require_second = evidence.get("phase") == "complete"
    else:
        require_second = evidence.get("phase") in ("twoWriterCASIncludingVerification", "reopenConstructorOnlyOSCacheRetained", "complete") or (
            evidence.get("phase") == "secondConnectionConstructor" and frame.get("event") == "operationFinished")
    if (require_second and second is None) or (second is not None and not settings_match(second, expected)):
        raise ValueError("第二写连接实际设置与请求不符。")


def settings_match(settings, expected):
    return isinstance(settings, dict) and settings.get("foreignKeys") is True and all(settings.get(k) == v for k, v in expected.items())


def assess_stream(stream, invocation, engine, scale, journal, configuration, scenario="legacy"):
    last, partial, samples, event_count = None, False, {}, 0
    phases = MIXED_PHASES if scenario == "workspaceMixed" else PHASE_SAMPLES
    started = set()
    stages = {}
    active_phase = None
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
        evidence = validate_frame(frame, invocation, engine, scale, journal, configuration, scenario)
        phase = evidence.get("phase")
        if frame.get("event") == "operationStarted" and phase in phases:
            if scenario == "workspaceMixed":
                if active_phase is not None or len(started) == len(phases) or list(phases)[len(started)] != phase:
                    raise ValueError("混合阶段顺序与工作负载不符。")
                active_phase = phase
            started.add(phase)
        if last and last.get("event") == "experimentResult":
            raise ValueError("实验终态之后还有事件。")
        if frame.get("event") == "operationFinished" and phase in phases:
            if scenario == "workspaceMixed":
                sample = evidence.get("seconds", [])
                if active_phase != phase or phase in samples or len(sample) != phases[phase]:
                    raise ValueError("混合阶段缺起点、重复结束或样本数不符。")
                active_phase = None
                stages[phase] = {key: evidence.get(key) for key in ("userCPUSeconds", "systemCPUSeconds", "peakResidentBytes",
                                 "diskBytes", "databaseBytes", "walBytes", "resourceBytes")}
                if any(type(value) not in (int, float) or not math.isfinite(value) or value < 0 for value in stages[phase].values()):
                    raise ValueError("混合场景资源观测无效。")
            samples[phase] = evidence.get("seconds", [])
        last = frame
        event_count += 1
    progress = {"stages": stages, "notReached": [p for p in phases if p not in started],
                "startedWithoutCompletion": [p for p in phases if p in started and p not in samples]}
    failed_terminal = last and last.get("event") == "experimentResult" and last["experiment"].get("status") == "failed"
    if invocation["timedOut"] and not failed_terminal:
        return "warning", {"outcome": "hardDeadline", "lastEvent": last,
                           "trailingPartialLine": partial, **progress}
    outcome, result = assess_terminal(last, samples, event_count, invocation, scale, scenario)
    return outcome, {**result, **progress}


def assess_terminal(last, samples, event_count, invocation, scale, scenario="legacy"):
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
        if scenario == "workspaceMixed" and result["limitReason"] == "searchCandidateBudget":
            validate_mixed_terminal(result, samples, scale, search_complete=False)
            return "warning", {"outcome": "partialSearchCoverage", "result": result, "samples": samples}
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
    if scenario == "workspaceMixed":
        validate_mixed_terminal(result, samples, scale)
    else:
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


def validate_mixed_terminal(result, samples, scale, search_complete=True):
    blocks = scale // 100
    expected = {"documents": blocks * 80, "tasks": blocks * 40, "records": blocks * 40,
                "occurrences": blocks * 40, "resources": blocks * 8, "bookmarks": blocks * 4,
                "collections": blocks * 4, "tags": blocks * 4, "recycled": blocks * 6,
                "documentVersions": blocks * 80 + 1, "resourceVersions": blocks * 8,
                "seedAPICalls": blocks * 115}
    if any(result.get(key) != value for key, value in expected.items()):
        raise ValueError("混合场景实际库计数不符。")
    if result.get("requests") != blocks * 107 + 2 or result.get("effects") != blocks * 107 + 1:
        raise ValueError("混合场景请求及效果计数不符。")
    eligible_objects = blocks * 94
    if search_complete != (eligible_objects <= 10_000):
        raise ValueError("混合场景搜索完整性与可扫描对象数量不符。")
    if not search_complete and (result.get("completed") != scale or result.get("phase") != "complete"):
        raise ValueError("搜索部分覆盖终态缺少完整库及阶段。")
    coverage = "complete" if search_complete else "partial"
    if result.get("searchCoverage") != coverage or result.get("searchScannedObjects") != min(eligible_objects, 10_000):
        raise ValueError("混合场景搜索覆盖与实际规模不符。")
    if result.get("resourceBytes", 0) <= 0:
        raise ValueError("缺少实际受管资源字节。")
    for marker in ("seedAssetStageSeconds", "seedCommitSeconds"):
        value = result.get(marker)
        if type(value) not in (int, float) or not math.isfinite(value) or value <= 0:
            raise ValueError("缺少实际种库API的分项计时。")
    if set(samples) != set(MIXED_PHASES):
        raise ValueError("混合场景未完成所有读、写、核对及重开。")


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


def validate_options(scale, engine, journal, scenario="legacy"):
    if scale not in SCALES or engine not in ("all", "grdb", "coreData") or journal not in ("wal", "delete"):
        return "未知探索规模/引擎/journal。"
    if scenario not in ("legacy", "workspaceMixed"):
        return "未知存储实验场景。"
    if scenario == "workspaceMixed" and (engine != "grdb" or journal != "wal" or scale < 100):
        return "混合场景仅支持显式GRDB/WAL且规模至少100。"
    if journal == "delete" and engine != "grdb":
        return "DELETE探索只允许显式GRDB；CoreData固定读路径不兼容。"
    if scale >= 10000 and engine != "grdb":
        return "大档本轮仅允许显式GRDB，不执行CoreData大档。"
    return None


def run(root, binary, scale, source_digest, make_gate, configuration="debug", engine="all", journal="wal", linked_libraries=None,
        scenario="legacy"):
    error = validate_options(scale, engine, journal, scenario)
    if error or configuration not in ("debug", "release"):
        return make_gate("storage-experiment", "failed", error or "未知构建配置。")
    directory = root / "build/storage-experiments" / str(uuid.uuid4())
    directory.mkdir(parents=True)
    manifest = {"schemaVersion": 1, "configuration": configuration, "selectedEngine": engine, "journal": journal, "scenario": scenario,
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
            request = request_for(engine_name, scale, Path(temporary), journal, configuration, scenario)
            (directory / f"{engine_name}.request.json").write_text(json.dumps(request, indent=2) + "\n")
            if scenario == "workspaceMixed" and record["freeBytesBeforeTemporaryRun"] < DISK_RESERVE_BYTES + STORE_LIMIT_BYTES:
                record.update(status="warning", evidence={"outcome": "diskPreflight", "notReached": list(MIXED_PHASES)})
                if status == "passed":
                    status = "warning"
            else:
                record.update(invoke([str(binary)], request, output, errors))
                try:
                    outcome, evidence = assess(output, record, engine_name, scale, journal, configuration, scenario)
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
