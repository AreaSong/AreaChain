"""固定SwiftSoup来源核验；不下载、不补丁构建缓存，也不扩展为通用依赖框架。"""

import hashlib
import json
from pathlib import Path


DIRECTORY = "ThirdParty/SwiftSoup"
UPSTREAM_MAP_SHA256 = "350d284a23010f93c7dfc19667fa5f941419fa4caf2be1a211e3ce56e3f14874"
PATCHED_SHA256 = {
    "Sources/ParseErrorList.swift": "5899613abe3f551ba25ed0ff3b71a05032007ab212ad9244ab53f653d26473df",
    "Sources/Parser.swift": "302d4d8d20bf9ca3ee71ba6607e9e547560ae516ef91d755450067dba06614b6",
}
PACKAGING_SHA256 = {
    "Package.swift": "1bcf9d8b46d69aa095ad82649af1b06aa5523ade015bf735af48c359c512060f",
    "PATCHES.md": "f8b67984d061460dc3af74d62ad66599c20644d208b0481db45fe7d672bf1267",
}


def contains(path):
    return str(path).startswith(DIRECTORY + "/")


def map_digest(values):
    return hashlib.sha256("\n".join(f"{path}:{digest}" for path, digest in sorted(values.items())).encode()).hexdigest()


def verified_sources(root, make_gate):
    """只有完整来源核验通过的固定原源码可保留上游格式。"""
    if check(root, [], make_gate)["status"] != "passed":
        return set()
    metadata = json.loads((Path(root) / DIRECTORY / "UPSTREAM.json").read_text(encoding="utf-8"))
    return {DIRECTORY + "/" + name for name in metadata["upstreamSHA256"] if name.startswith("Sources/")}


def check(root, paths, make_gate):
    base = Path(root) / DIRECTORY
    project = Path(root) / "AreaChain.xcodeproj/project.pbxproj"
    required = any(contains(path) for path in paths) or (project.is_file() and DIRECTORY in project.read_text(encoding="utf-8"))
    if not base.exists() and not base.is_symlink():
        return make_gate("swiftsoup-vendor", "failed" if required else "skipped", "固定SwiftSoup目录缺失。" if required else "当前项目未声明vendored SwiftSoup。")
    try:
        if base.is_symlink() or base.parent.is_symlink():
            raise ValueError("固定vendor目录或祖先不能是符号链接。")
        entries = list(base.rglob("*"))
        if any(path.is_symlink() for path in entries):
            raise ValueError("vendor内不允许符号链接。")
        if any(not path.is_file() and not path.is_dir() for path in entries):
            raise ValueError("vendor内含非普通文件。")
        metadata = json.loads((base / "UPSTREAM.json").read_text(encoding="utf-8"))
        expected_origin = {
            "repository": "https://github.com/scinfu/SwiftSoup.git", "tag": "2.14.3",
            "revision": "e7f85f4d3dd91ca9a1e94d3328aa1ed5120a8c0f", "license": "MIT", "patchVersion": "areachain-diagnostics-1",
        }
        if any(metadata.get(key) != value for key, value in expected_origin.items()):
            raise ValueError("SwiftSoup固定来源/版本/许可证声明不匹配。")
        original = metadata.get("upstreamSHA256")
        if not isinstance(original, dict) or map_digest(original) != UPSTREAM_MAP_SHA256:
            raise ValueError("原始来源清单与独立信任锚不匹配。")
        if metadata.get("patchedSHA256") != PATCHED_SHA256 or metadata.get("modifiedSourceFiles") != list(PATCHED_SHA256):
            raise ValueError("诊断补丁清单与独立信任锚不匹配。")
        expected = {path: digest for path, digest in original.items() if path.startswith("Sources/")}
        expected.update(PATCHED_SHA256)
        expected.update(PACKAGING_SHA256)
        expected["LICENSE"] = original["LICENSE"]
        expected["UPSTREAM-Package.txt"] = original["Package.swift"]
        actual = {path.relative_to(base).as_posix() for path in entries if path.is_file()}
        if actual != set(expected) | {"UPSTREAM.json"}:
            raise ValueError("vendor含缺失或未登记文件，不能作为格式检查豁免区。")
        for name, digest in expected.items():
            if hashlib.sha256((base / name).read_bytes()).hexdigest() != digest:
                raise ValueError(f"vendor内容摘要不匹配：{name}")
    except (OSError, UnicodeError, ValueError, KeyError, TypeError) as error:
        return make_gate("swiftsoup-vendor", "failed", str(error))
    return make_gate("swiftsoup-vendor", "passed", "固定上游全部源码、MIT、两处诊断补丁及library包装摘要均匹配；无链接/未登记文件。")
