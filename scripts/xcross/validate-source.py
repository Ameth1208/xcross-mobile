#!/usr/bin/env python3
"""Check the source/dependency/build inputs without signing or contacting Apple."""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import plistlib
import re

ROOT = Path(__file__).resolve().parents[2]


def tree_digest(directory: Path) -> str:
    digest = hashlib.sha256()
    for child in sorted(directory.rglob("*"), key=lambda path: path.relative_to(directory).parts):
        relative = child.relative_to(directory)
        if any(part in {".git", "__pycache__", ".build"} for part in relative.parts):
            continue
        if not (child.is_file() or child.is_symlink()):
            continue
        digest.update(relative.as_posix().encode() + b"\0")
        digest.update(os.readlink(child).encode() if child.is_symlink() else child.read_bytes())
        digest.update(b"\0")
    return digest.hexdigest()


def main() -> None:
    lock = json.loads((ROOT / "upstream.lock.json").read_text())
    failures = []
    for package in lock["vendoredPackages"]:
        directory = ROOT / package["path"]
        if not (directory / "Package.swift").is_file():
            failures.append(f"Missing vendored package: {package['path']}")
        elif tree_digest(directory) != package["treeSha256"]:
            failures.append(f"Vendored dependency differs from upstream.lock.json: {package['path']}")

    resolution = ROOT / lock["swiftPackageLock"]["path"]
    if not resolution.is_file():
        failures.append("The project Package.resolved is missing")
    elif hashlib.sha256(resolution.read_bytes()).hexdigest() != lock["swiftPackageLock"]["sha256"]:
        failures.append("Package.resolved changed; review and update the lock explicitly")
    else:
        pins = json.loads(resolution.read_text())["pins"]
        for pin in pins:
            if not re.fullmatch(r"[0-9a-f]{40}", pin["state"].get("revision", "")):
                failures.append(f"Dependency has no immutable revision: {pin['identity']}")

    for relative in ("AltStore/Info.plist", "AltWidget/Info.plist", "SideBackup/Info.plist",
                     "Mobile/Resources/Info.plist", "Mobile/Resources/XCrossMobile.entitlements"):
        try:
            with (ROOT / relative).open("rb") as file:
                plistlib.load(file)
        except (OSError, plistlib.InvalidFileException, ValueError) as error:
            failures.append(f"Invalid {relative}: {error}")

    config = (ROOT / "Build.xcconfig").read_text()
    if not re.search(r"^BASE_BUNDLE_ID\s*=\s*com\.xcross\.mobile\s*$", config, re.M):
        failures.append("Build.xcconfig does not use com.xcross.mobile")
    if "AGPL" not in (ROOT / "NOTICE.md").read_text():
        failures.append("Missing upstream attribution")

    # Shared is automatic in the main app/widget, but the helper explicitly opts
    # in only selected Shared files. Bundle+AltStore now uses this pure helper.
    project = (ROOT / "AltStore.xcodeproj/project.pbxproj").read_text()
    helper_membership = re.search(
        r"A8EEC36B2F4B0D8700F2436D /\* PBXFileSystemSynchronizedBuildFileExceptionSet \*/ = \{(.*?)\n\s*\};",
        project, re.S)
    if not helper_membership or "XCrossSigningIdentity.swift" not in helper_membership.group(1):
        failures.append("SideBackup must include Shared/XCrossSigningIdentity.swift alongside Bundle+AltStore.swift")
    if not (ROOT / "Shared/XCrossSigningIdentity.swift").is_file():
        failures.append("The shared XCross signing identity helper is missing")

    marker = json.loads((ROOT / "xcross-project.json").read_text())
    if (type(marker.get("schema")) is not int or marker["schema"] != 1
            or marker.get("buildBackend") != "xtool-local"
            or marker.get("bundleIdentifier") != "com.xcross.mobile"):
        failures.append("The project marker must select the local xtool backend")
    manifest = (ROOT / "Package.swift").read_text()
    if 'name: "XCrossMobile"' not in manifest or 'path: "Mobile/Sources"' not in manifest:
        failures.append("The SwiftPM application target is missing")
    if ".executableTarget(" in manifest or 'type: .static' in manifest:
        failures.append("xtool requires an automatic library as the root application product")
    if (ROOT / ".swift-version").read_text().strip() != "6.4.3":
        failures.append("The local Swift toolchain must match the documented 6.4.3 release")
    schema = (ROOT / "xtool.yml").read_text()
    for key, value in {"version": "1", "product": "XCrossMobile", "bundleID": "com.xcross.mobile",
                       "infoPath": "Mobile/Resources/Info.plist",
                       "entitlementsPath": "Mobile/Resources/XCrossMobile.entitlements"}.items():
        if not re.search(rf"^{key}:\s*{re.escape(value)}\s*$", schema, re.M):
            failures.append(f"xtool.yml has an unexpected {key}")
    for relative in re.findall(r"Mobile/Resources/[^\s]+\.png", schema):
        path = ROOT / relative
        if not path.is_file() or path.read_bytes()[:8] != b"\x89PNG\r\n\x1a\n":
            failures.append(f"Missing plain PNG resource: {relative}")
    with (ROOT / "Mobile/Resources/Info.plist").open("rb") as source:
        info = plistlib.load(source)
    if (info.get("CFBundleIdentifier") != "com.xcross.mobile"
            or info.get("CFBundleExecutable") != "XCrossMobile"
            or info.get("MinimumOSVersion") != "17.0"):
        failures.append("The local app identity or deployment target is inconsistent")
    if any(key in info for key in ("UIMainStoryboardFile", "UILaunchStoryboardName", "UIApplicationSceneManifest")):
        failures.append("The local target must not load legacy storyboards or scene delegates")
    if (info.get("UIFileSharingEnabled") is not True
            or info.get("BGTaskSchedulerPermittedIdentifiers") != [
                "com.xcross.mobile.refresh", "com.xcross.mobile.pairing"
            ]
            or info.get("UIBackgroundModes") != ["fetch", "processing"]):
        failures.append("The local app is missing USB bootstrap, refresh, or pairing background configuration")
    with (ROOT / "Mobile/Resources/XCrossMobile.entitlements").open("rb") as source:
        if plistlib.load(source) != {"get-task-allow": True}:
            failures.append("The base local app should not request unused app-group or paid entitlements")
    if not (ROOT / "scripts/xcross/prepare-local-build.py").is_file():
        failures.append("The pinned local dependency preparer is missing")

    # These files would turn an account-free build into an account-specific one.
    for relative in ("CodeSigning.xcconfig", "local.xcconfig"):
        if (ROOT / relative).exists():
            failures.append(f"Remove {relative} before producing the account-free build artifact")

    if failures:
        raise SystemExit("Source validation failed:\n- " + "\n- ".join(failures))
    print("Source inputs verified: vendored dependencies, SPM lock, local SwiftPM target, PNGs and xtool configuration.")
    print("This check does not compile Swift or validate signing/installing on an iPhone.")


if __name__ == "__main__":
    main()
