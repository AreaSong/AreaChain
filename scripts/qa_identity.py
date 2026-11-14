"""只读核验新 QA 包；签名、编译标识和 plist 必须同时匹配，不补写旧包。"""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import signing


def validate_entitlements(entitlements, mode="testing"):
    allowed = {"com.apple.security.app-sandbox", "com.apple.security.get-task-allow"}
    if mode == "testing":
        exceptions = {
            "com.apple.security.temporary-exception.files.absolute-path.read-only": ["/"],
            "com.apple.security.temporary-exception.mach-lookup.global-name": [
                "com.apple.testmanagerd", "com.apple.dt.testmanagerd.runner", "com.apple.coresymbolicationd"],
        }
        for key, value in exceptions.items():
            if key in entitlements and entitlements[key] != value:
                raise ValueError("测试宿主例外与实测 Xcode 权限不同")
        allowed.update(exceptions)
    elif mode != "interactive":
        raise ValueError("未知 QA 执行模式")
    if entitlements.get("com.apple.security.app-sandbox") is not True or set(entitlements) - allowed:
        raise ValueError("QA 权限必须仅限沙盒和调试，不得继承日用资料库或系统权限")


def read_entitlements(app):
    signed = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", str(app)],
                            check=True, capture_output=True)
    return plistlib.loads(signed.stdout)


def verify(app, expected_identifier=None, mode="testing"):
    app = Path(app).resolve(strict=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True, capture_output=True)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    identifier = info.get("CFBundleIdentifier", "")
    if not (identifier == "com.areachain.privacy-qa" or identifier.startswith("com.areachain.privacy-qa.")):
        raise ValueError("不是明确的 QA 标识")
    if expected_identifier is not None and identifier != expected_identifier:
        raise ValueError("QA 标识与本批不符")
    if (info.get("AreaChainBuildIdentitySchema") != "1" or info.get("AreaChainBuildRole") != "qa"
            or info.get("AreaChainQABundleIdentifier") != identifier or info.get("AreaChainQAExecutionMode") != mode
            or identifier.endswith(".interactive") != (mode == "interactive")):
        raise ValueError("QA 构建身份缺失或矛盾")
    binary = app / "Contents/MacOS/AreaChain"
    # 新版 Xcode 的 Debug 执行器将应用代码放在同签名包的 debug.dylib；两种装配均需检查。
    images = [binary]
    debug = binary.with_name("AreaChain.debug.dylib")
    if debug.is_file():
        images.append(debug)
    symbols = "\n".join(subprocess.check_output(["nm", "-g", str(image)], text=True) for image in images)
    names = {line.split()[-1] for line in symbols.splitlines() if line.split()}
    if "_AreaChainQABuildIdentityV1" not in names or "_AreaChainApplicationBuildIdentityV1" in names:
        raise ValueError("QA 编译身份缺失或矛盾")
    if ("_AreaChainInteractiveQABuildIdentityV1" in names) != (mode == "interactive"):
        raise ValueError("QA 编译模式与请求不符")
    if mode == "interactive" and any(app.rglob("*.xctest")):
        raise ValueError("交互 QA 不得包含测试插件")
    validate_entitlements(read_entitlements(app), mode)
    policy = signing.verify_app(app, "Debug", {"mode": "local", "bundleIdentifier": identifier,
        "teamIdentifier": "", "systemUnlockConfigured": False, "distributionReady": False})
    return {"schema": 1, "role": "qa", "mode": mode, "bundleIdentifier": identifier,
            "compiledIdentity": "AreaChainQABuildIdentityV1", "signatureVerified": True, "signingPolicy": policy,
            "codeImages": {image.name: hashlib.sha256(image.read_bytes()).hexdigest() for image in images},
            "executableSHA256": hashlib.sha256(binary.read_bytes()).hexdigest()}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--expected-identifier")
    parser.add_argument("--mode", choices=("testing", "interactive"), default="testing")
    args = parser.parse_args()
    try:
        print(json.dumps(verify(args.app, args.expected_identifier, args.mode), sort_keys=True))
    except (OSError, ValueError, subprocess.CalledProcessError):
        print("QA 构建身份核验失败", file=sys.stderr)
        sys.exit(1)
