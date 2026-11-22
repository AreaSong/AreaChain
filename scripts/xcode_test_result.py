"""核对本次 xcodebuild 保存的测试结果，不解析编译输出或搜索历史结果。"""

import argparse
import json
from pathlib import Path
import subprocess
import sys


INVALID_RESULT = 4  # 与 xcodebuild 的测试失败状态 65 区分。
COUNTS = ("passedTests", "failedTests", "expectedFailures", "skippedTests")


def read_counts(record, label):
    if not isinstance(record, dict):
        raise ValueError(f"结果中的{label}不是对象。")
    counts = {}
    for key in COUNTS:
        count = record.get(key)
        if type(count) is not int or count < 0:
            raise ValueError(f"结果中的{label}计数 {key} 无效。")
        counts[key] = count
    return counts


def verified_counts(summary):
    if not isinstance(summary, dict):
        raise ValueError("结果摘要不是对象。")
    state = summary.get("result")
    if state not in ("Passed", "Expected Failure"):
        raise ValueError(f"Xcode 测试结果终态为 {state!r}。")
    methods = summary.get("totalTestCount")
    configurations = summary.get("devicesAndConfigurations")
    if type(methods) is not int or methods <= 0 or not isinstance(configurations, list) or not configurations:
        raise ValueError("结果中没有可核对的测试方法及执行配置。")

    # 顶层计方法，配置组计实例。Swift Testing 参数化的两个计数可以不同。
    method_counts = read_counts(summary, "方法")
    totals = dict.fromkeys(COUNTS, 0)
    for configuration in configurations:
        for key, count in read_counts(configuration, "执行配置").items():
            totals[key] += count
    if method_counts["failedTests"] or totals["failedTests"]:
        raise ValueError("结果的通过终态与失败执行计数冲突。")
    if state == "Expected Failure" and not (method_counts["expectedFailures"] and totals["expectedFailures"]):
        raise ValueError("结果的预期失败终态与执行计数冲突。")
    if not all(counts["passedTests"] or counts["expectedFailures"] for counts in (method_counts, totals)):
        raise ValueError(f"没有实际执行的测试（跳过 {totals['skippedTests']}）。")
    return methods, totals


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("result_bundle", type=Path)
    args = parser.parse_args(argv)
    bundle = args.result_bundle
    try:
        if not bundle.is_dir() or bundle.is_symlink():
            raise ValueError("本次结果包缺失或不是实际目录。")
        result = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(bundle)],
                                stdout=subprocess.PIPE, text=True, check=False)
        if result.returncode:
            raise ValueError(f"xcresulttool 读取摘要失败（退出码 {result.returncode}）。")
        methods, totals = verified_counts(json.loads(result.stdout))
    except (OSError, ValueError) as error:
        print(f"Xcode 测试结果未通过 [{bundle}] {error}", file=sys.stderr)
        return INVALID_RESULT
    print(f"Xcode 测试结果通过 [{bundle}] {methods} 个方法，{totals['passedTests']} 项通过，"
          f"{totals['expectedFailures']} 项预期失败，{totals['skippedTests']} 项跳过。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
