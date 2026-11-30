#!/usr/bin/env python3
"""Package the Xcode archive with correct ad-hoc entitlements for later re-signing.

This does NOT create an Apple-valid signature or a provisioning profile. Signing
with the user's own Apple account happens on their Windows PC/iPhone, never CI.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile
from collections.abc import Mapping

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "cli"))
from mobile_workflow import MobileError, validate_ipa

BUNDLE_ID = "com.xcross.mobile"
PLACEHOLDER_TEAM = "XYZ0123456"


def read_build_provenance(environment: Mapping[str, str] | None = None) -> dict[str, str]:
    """Identify the exact dispatch/commit without trusting branch-name timing.

    Local macOS builds may leave GitHub fields empty. On GitHub, a complete run
    identity is required, including for a manually dispatched build without a
    request ID. No other environment variables are copied into the manifest.
    """
    environment = os.environ if environment is None else environment
    fields = {
        "sourceCommit": ("XCROSS_SOURCE_SHA", r"[0-9a-f]{40}"),
        "repository": ("XCROSS_REPOSITORY", r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+"),
        "requestId": ("XCROSS_REQUEST_ID", r"[0-9a-f]{32}"),
        "runId": ("XCROSS_RUN_ID", r"[1-9][0-9]*"),
        "runAttempt": ("XCROSS_RUN_ATTEMPT", r"[1-9][0-9]*"),
    }
    provenance = {}
    for field, (variable, pattern) in fields.items():
        value = environment.get(variable, "")
        if value and not re.fullmatch(pattern, value):
            raise ValueError(f"Invalid {variable} in build provenance")
        provenance[field] = value

    remote = environment.get("GITHUB_ACTIONS") == "true" or any(
        provenance[field] for field in ("repository", "requestId", "runId", "runAttempt")
    )
    if remote:
        for field in ("sourceCommit", "repository", "runId", "runAttempt"):
            if not provenance[field]:
                raise ValueError(f"Missing {fields[field][0]} in GitHub build provenance")

    expected = environment.get("XCROSS_EXPECTED_SHA", "")
    if expected:
        if not re.fullmatch(r"[0-9a-f]{40}", expected):
            raise ValueError("XCROSS_EXPECTED_SHA must be a 40-character lowercase commit hash")
        if expected != provenance["sourceCommit"]:
            raise ValueError("The branch moved before the build started; expected commit does not match github.sha")
    return provenance


def read_info(bundle: Path) -> dict:
    with (bundle / "Info.plist").open("rb") as handle:
        info = plistlib.load(handle)
    if not isinstance(info, dict):
        raise ValueError(f"Invalid Info.plist in {bundle.name}")
    return info


def make_entitlements(bundle_id: str) -> dict:
    if bundle_id != BUNDLE_ID and not bundle_id.startswith(BUNDLE_ID + "."):
        raise ValueError(f"Unexpected bundle identifier: {bundle_id}")
    # Keep only the free-account requirements. Do not copy upstream's push/Siri
    # entitlements into an IPA that is intended for personal-team provisioning.
    return {
        "application-identifier": f"{PLACEHOLDER_TEAM}.{bundle_id}",
        "com.apple.developer.team-identifier": PLACEHOLDER_TEAM,
        "com.apple.security.application-groups": [f"group.{BUNDLE_ID}"],
        "get-task-allow": True,
    }


def sign_bundle(bundle: Path, entitlements_dir: Path, ldid: str) -> None:
    info = read_info(bundle)
    bundle_id = info.get("CFBundleIdentifier", "")
    entitlements = make_entitlements(bundle_id)
    executable_name = info.get("CFBundleExecutable", "")
    if not executable_name or Path(executable_name).name != executable_name:
        raise ValueError(f"Invalid executable name in {bundle.name}")
    executable = bundle / executable_name
    if not executable.is_file() or executable.is_symlink():
        raise ValueError(f"Missing executable in {bundle.name}")
    entitlements_file = entitlements_dir / f"{bundle_id}.plist"
    with entitlements_file.open("wb") as handle:
        plistlib.dump(entitlements, handle)
    subprocess.run([ldid, "-S" + str(entitlements_file), str(executable)], check=True)


def zip_tree(directory: Path, destination: Path) -> None:
    """Write a flat iOS IPA accepted by the Windows installer, with executable bits."""
    with zipfile.ZipFile(destination, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as output:
        for path in sorted(directory.rglob("*")):
            name = path.relative_to(directory).as_posix()
            if path.is_symlink():
                raise ValueError(f"Symlink cannot be installed by XCross CLI: {name}")
            elif path.is_file():
                output.write(path, name)
            elif not path.is_dir():
                raise ValueError(f"Special file cannot be installed by XCross CLI: {name}")


def unpack_helper(ipa: Path, destination: Path) -> Path:
    """The embedded helper is produced by our build; reject malformed ZIP paths."""
    with zipfile.ZipFile(ipa) as source:
        for entry in source.infolist():
            relative = PurePosixPath(entry.filename)
            if relative.is_absolute() or ".." in relative.parts or "\\" in entry.filename:
                raise ValueError("Unsafe path in SideBackup.ipa")
            if stat.S_ISLNK(entry.external_attr >> 16):
                raise ValueError("Unexpected symlink inside the SideBackup helper")
            source.extract(entry, destination)
            target = destination.joinpath(*relative.parts)
            mode = entry.external_attr >> 16
            if target.is_file() and mode:
                target.chmod(stat.S_IMODE(mode))
    apps = list((destination / "Payload").glob("*.app"))
    if len(apps) != 1 or apps[0].name != "SideBackup.app":
        raise ValueError("Expected exactly Payload/SideBackup.app inside SideBackup.ipa")
    return apps[0]


def package_archive(archive: Path, output_dir: Path, ldid: str, toolchain: str = "") -> dict:
    provenance = read_build_provenance()
    original = archive / "Products/Applications/SideStore.app"
    info = read_info(original)
    if info.get("CFBundleIdentifier") != BUNDLE_ID:
        raise ValueError("Archive has the wrong identity; build with scripts/xcross/build-ipa.sh")
    if info.get("CFBundleDisplayName") != "XCross Mobile":
        raise ValueError("Archive is missing the XCross Mobile display name")
    if info.get("CFBundleExecutable") != "SideStore":
        raise ValueError("Archive executable must retain its internal SideStore name")
    output_dir.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="xcross-package-", dir=output_dir) as temporary:
        work = Path(temporary)
        payload_root = work / "stage"
        app = payload_root / "Payload/SideStore.app"
        shutil.copytree(original, app, symlinks=True)
        entitlements = work / "entitlements"
        entitlements.mkdir()

        # No certificate/profile from the build host may enter the artifact.
        for profile in app.rglob("embedded.mobileprovision"):
            profile.unlink()

        helper_ipa = app / "SideBackup.ipa"
        if not helper_ipa.is_file() or helper_ipa.is_symlink():
            raise ValueError("Archive is missing the built SideBackup.ipa resource")
        helper_root = work / "helper"
        helper = unpack_helper(helper_ipa, helper_root)
        if read_info(helper).get("CFBundleIdentifier") != BUNDLE_ID + ".SideBackup":
            raise ValueError("SideBackup identity does not match XCross Mobile")
        for profile in helper.rglob("embedded.mobileprovision"):
            profile.unlink()
        sign_bundle(helper, entitlements, ldid)
        zip_tree(helper_root, helper_ipa)

        for extension in sorted(app.glob("PlugIns/*.appex")):
            sign_bundle(extension, entitlements, ldid)
        sign_bundle(app, entitlements, ldid)

        packaged = work / "XCrossMobile.ipa"
        zip_tree(payload_root, packaged)
        # Use the actual downstream validator: malformed/Windows-ambiguous paths
        # must fail here, before publishing an IPA the bootstrap would refuse.
        try:
            validate_ipa(packaged)
        except MobileError as error:
            raise ValueError(f"Packaged IPA is incompatible with the XCross installer: {error}") from error
        digest = hashlib.sha256(packaged.read_bytes()).hexdigest()
        metadata = {
            "schemaVersion": 1,
            "name": "XCross Mobile",
            "bundleIdentifier": BUNDLE_ID,
            "version": info.get("CFBundleShortVersionString"),
            "build": info.get("CFBundleVersion"),
            "ipa": "XCrossMobile.ipa",
            "sha256": digest,
            "signature": "ad-hoc; local Apple-account signing required before installation",
            "deviceTesting": "not performed by this packaging step",
            "toolchain": toolchain.strip(),
            "sourceProvenance": json.loads((ROOT / "upstream.lock.json").read_text()),
            **provenance,
        }
        (work / "build-manifest.json").write_text(json.dumps(metadata, indent=2) + "\n")
        (work / "SHA256SUMS").write_text(f"{digest}  XCrossMobile.ipa\n")
        for filename in ("XCrossMobile.ipa", "build-manifest.json", "SHA256SUMS"):
            os.replace(work / filename, output_dir / filename)
    return metadata


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, default=ROOT / "dist")
    parser.add_argument("--toolchain-file", type=Path)
    args = parser.parse_args()
    ldid = shutil.which("ldid")
    if not ldid:
        parser.error("ldid is required; on macOS run: brew install ldid")
    toolchain = args.toolchain_file.read_text() if args.toolchain_file else ""
    try:
        metadata = package_archive(args.archive, args.output_dir, ldid, toolchain)
    except (OSError, ValueError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        raise SystemExit(f"Packaging failed: {error}") from error
    print(f"Created {args.output_dir / metadata['ipa']} (SHA-256 {metadata['sha256']})")


if __name__ == "__main__":
    main()
