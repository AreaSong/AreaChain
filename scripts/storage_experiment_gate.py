"""共享包门禁的显式存储探索阶段；无独立 CLI，不使用真实资料库。"""

import hashlib
import json
import math
import platform
from pathlib import Path
import subprocess
import tempfile
import time
import uuid


SCALES = (10, 100, 1000)
HARD_SECONDS = 180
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


def request_for(engine, scale, root):
    identity = "00000000-0000-4000-8000-000000000001"
    return {"format": 1, "root": str(root), "library": identity, "task": identity,
            "occurrence": identity, "expectedRevision": identity, "newRevision": identity,
            "command": "complete", "mode": "storageExperiment", "busyMilliseconds": 3000,
            "factSeconds": 500, "experiment": {"engine": engine, "scale": scale, "samples": 5, "seed": 7341}}


def assess(path, invocation, engine, scale):
    frames, partial = [], False
    for line in path.read_bytes().splitlines(keepends=True):
        if not line.endswith(b"\n") and invocation["timedOut"]:
            partial = True
            continue
        frame = json.loads(line)
        evidence = frame.get("experiment", {})
        if frame.get("pid") != invocation["pid"] or evidence.get("engine") != engine or evidence.get("requested") != scale:
            raise ValueError("实验事件 PID、引擎或规模与本次请求不符。")
        frames.append(frame)
    if invocation["timedOut"]:
        return "warning", {"outcome": "hardDeadline", "lastEvent": frames[-1] if frames else None,
                           "trailingPartialLine": partial}
    if invocation["exitCode"] != 0 or not frames or frames[-1].get("event") != "experimentResult":
        raise ValueError("实验进程未提供有效终态；退出成功本身不是测量完成。")
    result = frames[-1]["experiment"]
    if result.get("status") == "limited" and result.get("limitReason"):
        return "warning", {"outcome": "softLimit", "result": result}
    if result.get("status") != "passed" or result.get("phase") != "complete" or result.get("completed") != scale:
        raise ValueError("实验未达到请求规模或未完成全部阶段。")
    tasks = (scale + 1) // 2
    expected = {"documents": scale, "tasks": tasks, "records": scale - tasks, "occurrences": tasks,
                "blocks": 6 * scale, "tables": scale, "cells": 4 * scale, "references": 2 * scale,
                "seedAPICalls": tasks + scale}
    if any(result.get(key) != value for key, value in expected.items()) or result.get("payloadBytes", 0) <= 0:
        raise ValueError("实验实际对象计数或载荷清单不符。")
    samples = {}
    for frame in frames:
        evidence = frame["experiment"]
        if frame.get("event") == "operationFinished" and evidence.get("phase") in PHASES:
            samples[evidence["phase"]] = evidence.get("seconds", [])
    if set(samples) != set(PHASES) or any(len(values) != PHASE_SAMPLES[phase] or any(not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0
                                      for value in values) for phase, values in samples.items()):
        raise ValueError("实验阶段或原始样本未完整到达。")
    return "passed", {"outcome": "complete", "result": result, "samples": samples}


def public_hardware():
    values = {}
    for key in ("hw.model", "hw.memsize", "hw.physicalcpu", "hw.logicalcpu", "machdep.cpu.brand_string"):
        try:
            result = subprocess.run(["sysctl", "-n", key], capture_output=True, text=True, timeout=5, check=False)
            values[key] = result.stdout.strip() if result.returncode == 0 else None
        except (OSError, subprocess.TimeoutExpired):
            values[key] = None
    return values


def run(root, binary, scale, source_digest, make_gate):
    if scale not in SCALES:
        return make_gate("storage-experiment", "failed", "未授权的探索规模。")
    directory = root / "build/storage-experiments" / str(uuid.uuid4())
    directory.mkdir(parents=True)
    manifest = {"schemaVersion": 1, "configuration": "debug", "sourceDigest": source_digest,
                "binarySha256": hashlib.sha256(binary.read_bytes()).hexdigest(), "scale": scale,
                "hardDeadlineSeconds": HARD_SECONDS, "operationBudget": "soft after synchronous return",
                "architecture": platform.machine(), "macOS": platform.mac_ver()[0], "hardware": public_hardware(),
                "powerThermalState": "not captured", "startedAtUnixSeconds": time.time(), "runs": []}
    status = "passed"
    for engine in ("grdb", "coreData"):
        output, errors = directory / f"{engine}.jsonl", directory / f"{engine}.stderr.log"
        record = {"engine": engine, "eventsPath": str(output), "stderrPath": str(errors)}
        with tempfile.TemporaryDirectory(prefix="AreaChain-StorageScale-") as temporary:
            request = request_for(engine, scale, Path(temporary))
            (directory / f"{engine}.request.json").write_text(json.dumps(request, indent=2) + "\n")
            record.update(invoke([str(binary)], request, output, errors))
            try:
                outcome, evidence = assess(output, record, engine, scale)
                record.update(status=outcome, evidence=evidence)
                if outcome == "warning" and status == "passed":
                    status = "warning"
            except (OSError, ValueError, KeyError, TypeError) as error:
                record.update(status="failed", reason=str(error)); status = "failed"
        record["temporaryRootRemovedAfterReap"] = not Path(temporary).exists()
        manifest["runs"].append(record)
        (directory / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    result = make_gate("storage-experiment", status,
                       f"显式 Debug 探索规模 {scale}；原始阶段与失败保留在 {directory}；不是产品 SLA 或 1万/10万验收。")
    result["experiment"] = manifest
    result["artifactDirectory"] = str(directory)
    return result
