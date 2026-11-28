#!/usr/bin/env python3
"""
跨平台注入 iOS Info.plist / Podfile 与 Android AndroidManifest.xml 所需权限和配置。
在运行 `flutter create --platforms=ios,android --org com.photoview .` 后自动调用。
"""

from pathlib import Path
import plistlib
import re
import sys

ROOT = Path(__file__).resolve().parent.parent


def patch_ios_info_plist() -> None:
    plist_path = ROOT / "ios" / "Runner" / "Info.plist"
    if not plist_path.exists():
        print("[skip] 未找到 ios/Runner/Info.plist")
        return

    with plist_path.open("rb") as f:
        data = plistlib.load(f)

    data["CFBundleDisplayName"] = "光匣"
    data["NSLocalNetworkUsageDescription"] = (
        "用于发现并连接局域网内的 Windows 共享文件夹以浏览照片原片。"
    )
    data["NSBonjourServices"] = ["_smb._tcp"]
    data["NSPhotoLibraryAddUsageDescription"] = (
        "用于将局域网中的原片无损保存到您的 iPhone 系统相册（完整保留 EXIF）。"
    )
    data["NSPhotoLibraryUsageDescription"] = (
        "用于保存局域网照片原片到系统相册。"
    )
    # 避免 iOS 侧载与局域网 HTTP/SMB 附加资源被拦截
    data["ITSAppUsesNonExemptEncryption"] = False

    with plist_path.open("wb") as f:
        plistlib.dump(data, f)
    print(f"[ok] 已注入 iOS 局域网/Bonjour/相册权限 -> {plist_path}")


def patch_ios_podfile() -> None:
    podfile_path = ROOT / "ios" / "Podfile"
    if not podfile_path.exists():
        print("[skip] 未找到 ios/Podfile（若已启用 SwiftPM 可忽略）")
        return

    content = podfile_path.read_text(encoding="utf-8")
    # 强制最低版本为 iOS 15.0（AMSMB2 与 Swift Concurrency 要求）
    if re.search(r"^\s*#?\s*platform\s+:ios", content, re.MULTILINE):
        content = re.sub(
            r"^\s*#?\s*platform\s+:ios.*$",
            "platform :ios, '15.0'",
            content,
            count=1,
            flags=re.MULTILINE,
        )
    else:
        content = "platform :ios, '15.0'\n" + content

    # 确保动态链接 use_frameworks!（libsmb2 LGPL 规范与 Swift Pod 必需）
    if "use_frameworks!" not in content:
        content = content.replace(
            "target 'Runner' do",
            "target 'Runner' do\n  use_frameworks!",
            1,
        )

    podfile_path.write_text(content, encoding="utf-8")
    print(f"[ok] 已更新 iOS Podfile (iOS 15.0 + use_frameworks!) -> {podfile_path}")


def patch_ios_pbxproj_deployment_target() -> None:
    pbx_path = ROOT / "ios" / "Runner.xcodeproj" / "project.pbxproj"
    if not pbx_path.exists():
        print("[skip] 未找到 project.pbxproj")
        return

    content = pbx_path.read_text(encoding="utf-8")
    updated = re.sub(
        r"IPHONEOS_DEPLOYMENT_TARGET = \d+\.\d+;",
        "IPHONEOS_DEPLOYMENT_TARGET = 15.0;",
        content,
    )
    if updated != content:
        pbx_path.write_text(updated, encoding="utf-8")
        print(f"[ok] 已同步 Xcode Deployment Target -> 15.0 ({pbx_path})")

    app_fw_plist = ROOT / "ios" / "Flutter" / "AppFrameworkInfo.plist"
    if app_fw_plist.exists():
        with app_fw_plist.open("rb") as f:
            fw_data = plistlib.load(f)
        fw_data["MinimumOSVersion"] = "15.0"
        with app_fw_plist.open("wb") as f:
            plistlib.dump(fw_data, f)
        print(f"[ok] 已同步 AppFrameworkInfo.plist MinimumOSVersion -> 15.0 ({app_fw_plist})")


def patch_android_manifest() -> None:
    manifest_path = ROOT / "android" / "app" / "src" / "main" / "AndroidManifest.xml"
    if not manifest_path.exists():
        print("[skip] 未找到 AndroidManifest.xml")
        return

    content = manifest_path.read_text(encoding="utf-8")
    required_perms = [
        '    <uses-permission android:name="android.permission.INTERNET" />',
        '    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />',
        '    <uses-permission android:name="android.permission.ACCESS_WIFI_STATE" />',
        '    <uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE" android:maxSdkVersion="28" />',
    ]

    missing = [p for p in required_perms if p.strip() not in content]
    if missing:
        insert_block = "\n".join(missing) + "\n    <application"
        content = content.replace("<application", insert_block, 1)

    content = re.sub(
        r'android:label="[^"]*"',
        'android:label="光匣"',
        content,
        count=1,
    )

    manifest_path.write_text(content, encoding="utf-8")
    print(f"[ok] 已注入 Android 权限与应用名 -> {manifest_path}")


def main() -> int:
    patch_ios_info_plist()
    patch_ios_podfile()
    patch_ios_pbxproj_deployment_target()
    patch_android_manifest()
    return 0


if __name__ == "__main__":
    sys.exit(main())
