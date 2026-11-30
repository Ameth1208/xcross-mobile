"""Packaging regression tests; fixtures are not compiled applications."""
from __future__ import annotations

import importlib.util
import hashlib
import json
from pathlib import Path
import plistlib
import stat
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import zipfile

MODULE_PATH = Path(__file__).resolve().parents[1] / "package_ipa.py"
SPEC = importlib.util.spec_from_file_location("package_ipa", MODULE_PATH)
package = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(package)


def app_bundle(path: Path, bundle_id: str, executable: str) -> Path:
    path.mkdir(parents=True)
    with (path / "Info.plist").open("wb") as file:
        plistlib.dump({
            "CFBundleIdentifier": bundle_id,
            "CFBundleExecutable": executable,
            "CFBundleDisplayName": "XCross Mobile",
            "CFBundleShortVersionString": "0.1.1",
            "CFBundleVersion": "1",
        }, file)
    (path / executable).write_bytes(b"Packaging test fixture; not an actual Mach-O")
    (path / executable).chmod(0o755)
    return path


class PackagingTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.archive = self.root / "App.xcarchive"
        self.app = app_bundle(self.archive / "Products/Applications/SideStore.app",
                              package.BUNDLE_ID, "SideStore")
        app_bundle(self.app / "PlugIns/AltWidgetExtension.appex",
                   package.BUNDLE_ID + ".AltWidget", "AltWidgetExtension")
        helper_root = self.root / "helper"
        helper = app_bundle(helper_root / "Payload/SideBackup.app",
                            package.BUNDLE_ID + ".SideBackup", "SideBackup")
        (helper / "embedded.mobileprovision").write_bytes(b"test-profile")
        package.zip_tree(helper_root, self.app / "SideBackup.ipa")
        self.output = self.root / "output"

    def test_entitlements_do_not_request_paid_capabilities(self) -> None:
        entitlements = package.make_entitlements(package.BUNDLE_ID)
        self.assertEqual(entitlements["com.apple.security.application-groups"], ["group.com.xcross.mobile"])
        self.assertNotIn("aps-environment", entitlements)
        self.assertNotIn("com.apple.developer.siri", entitlements)
        self.assertEqual(entitlements["application-identifier"], "XYZ0123456.com.xcross.mobile")

    def test_rejects_unrelated_bundle_identity(self) -> None:
        with self.assertRaises(ValueError):
            package.make_entitlements("com.xcross.mobile-malicious")

    def test_packages_executables_profiles_and_matching_helper(self) -> None:
        (self.app / "embedded.mobileprovision").write_bytes(b"test-profile")
        signed = []
        def signer(command, check):
            self.assertTrue(check)
            with Path(command[1][2:]).open("rb") as file:
                signed.append(plistlib.load(file)["application-identifier"])
        with patch.object(package.subprocess, "run", side_effect=signer):
            result = package.package_archive(self.archive, self.output, "ldid-test")
        self.assertEqual(len(signed), 3)
        self.assertEqual(signed[-1], "XYZ0123456.com.xcross.mobile")
        self.assertEqual(result["signature"], "ad-hoc; local Apple-account signing required before installation")
        with zipfile.ZipFile(self.output / "XCrossMobile.ipa") as ipa:
            executable = ipa.getinfo("Payload/SideStore.app/SideStore")
            self.assertEqual(stat.S_IMODE(executable.external_attr >> 16), 0o755)
            self.assertFalse(any(name.endswith("embedded.mobileprovision") for name in ipa.namelist()))
            helper_bytes = ipa.read("Payload/SideStore.app/SideBackup.ipa")
            helper_file = self.root / "extracted-helper.ipa"
            helper_file.write_bytes(helper_bytes)
            with zipfile.ZipFile(helper_file) as helper:
                self.assertFalse(any(name.endswith("embedded.mobileprovision") for name in helper.namelist()))
        self.assertTrue((self.app / "embedded.mobileprovision").exists(), "Do not mutate the Xcode archive")
        self.assertTrue((self.output / "SHA256SUMS").read_text().startswith(result["sha256"]))

    def test_signing_failure_does_not_replace_previous_artifact(self) -> None:
        self.output.mkdir()
        previous = self.output / "XCrossMobile.ipa"
        previous.write_bytes(b"previous-good-artifact")
        with patch.object(package.subprocess, "run", side_effect=subprocess.CalledProcessError(1, ["ldid"])):
            with self.assertRaises(subprocess.CalledProcessError):
                package.package_archive(self.archive, self.output, "ldid-test")
        self.assertEqual(previous.read_bytes(), b"previous-good-artifact")

    def test_packaged_fixture_satisfies_mobile_installer_contract(self) -> None:
        with patch.object(package.subprocess, "run"):
            package.package_archive(self.archive, self.output, "ldid-test")
        plist_path, info = package.validate_ipa(self.output / "XCrossMobile.ipa")
        self.assertEqual(plist_path, "Payload/SideStore.app/Info.plist")
        self.assertEqual(info["CFBundleIdentifier"], package.BUNDLE_ID)
        self.assertEqual(info["CFBundleExecutable"], "SideStore")

    def test_manifest_matches_dispatch_and_exact_ipa_checksum(self) -> None:
        environment = {
            "GITHUB_ACTIONS": "true",
            "XCROSS_REQUEST_ID": "a" * 32,
            "XCROSS_SOURCE_SHA": "b" * 40,
            "XCROSS_EXPECTED_SHA": "b" * 40,
            "XCROSS_REPOSITORY": "owner/xcross-mobile",
            "XCROSS_RUN_ID": "123456789",
            "XCROSS_RUN_ATTEMPT": "2",
            "NOT_FOR_PUBLICATION": "must-not-enter-manifest",
        }
        with patch.dict(package.os.environ, environment, clear=True), patch.object(package.subprocess, "run"):
            result = package.package_archive(self.archive, self.output, "ldid-test", "Xcode test fixture")
        manifest = json.loads((self.output / "build-manifest.json").read_text())
        self.assertEqual(manifest, result)
        self.assertEqual(manifest["sourceCommit"], "b" * 40)
        self.assertEqual(manifest["requestId"], "a" * 32)
        self.assertEqual(manifest["repository"], "owner/xcross-mobile")
        self.assertEqual(manifest["runId"], "123456789")
        self.assertEqual(manifest["runAttempt"], "2")
        self.assertNotIn("must-not-enter-manifest", (self.output / "build-manifest.json").read_text())
        digest = hashlib.sha256((self.output / "XCrossMobile.ipa").read_bytes()).hexdigest()
        self.assertEqual(manifest["sha256"], digest)
        self.assertEqual((self.output / "SHA256SUMS").read_text(), f"{digest}  XCrossMobile.ipa\n")

    def test_local_and_manual_dispatch_provenance_are_explicit(self) -> None:
        local = package.read_build_provenance({})
        self.assertEqual(local, dict.fromkeys(("sourceCommit", "repository", "requestId", "runId", "runAttempt"), ""))
        manual = package.read_build_provenance({
            "GITHUB_ACTIONS": "true",
            "XCROSS_SOURCE_SHA": "c" * 40,
            "XCROSS_REPOSITORY": "owner/xcross-mobile",
            "XCROSS_RUN_ID": "123456789",
            "XCROSS_RUN_ATTEMPT": "1",
        })
        self.assertEqual(manual["requestId"], "")
        self.assertEqual(manual["sourceCommit"], "c" * 40)

    def test_changed_branch_is_rejected_before_replacing_previous_artifact(self) -> None:
        self.output.mkdir()
        previous = self.output / "XCrossMobile.ipa"
        previous.write_bytes(b"previous-good-artifact")
        with patch.dict(package.os.environ, {
            "XCROSS_SOURCE_SHA": "a" * 40,
            "XCROSS_EXPECTED_SHA": "b" * 40,
        }, clear=True), patch.object(package.subprocess, "run") as signer:
            with self.assertRaisesRegex(ValueError, "branch moved"):
                package.package_archive(self.archive, self.output, "ldid-test")
            signer.assert_not_called()
        self.assertEqual(previous.read_bytes(), b"previous-good-artifact")

    def test_rejects_malformed_provenance_inputs(self) -> None:
        invalid = {
            "XCROSS_SOURCE_SHA": "$(echo unsafe)",
            "XCROSS_EXPECTED_SHA": "a" * 40 + "\n",
            "XCROSS_REQUEST_ID": "a" * 32 + ";command",
            "XCROSS_REPOSITORY": "owner/repo/extra",
            "XCROSS_RUN_ID": "-1",
            "XCROSS_RUN_ATTEMPT": "0",
        }
        for name, value in invalid.items():
            with self.subTest(variable=name), self.assertRaisesRegex(ValueError, name):
                package.read_build_provenance({name: value})

    def test_github_provenance_must_identify_a_complete_run(self) -> None:
        with self.assertRaisesRegex(ValueError, "XCROSS_SOURCE_SHA"):
            package.read_build_provenance({"GITHUB_ACTIONS": "true"})
        with self.assertRaisesRegex(ValueError, "XCROSS_RUN_ATTEMPT"):
            package.read_build_provenance({
                "XCROSS_SOURCE_SHA": "a" * 40,
                "XCROSS_REPOSITORY": "owner/xcross-mobile",
                "XCROSS_RUN_ID": "123456789",
            })

    def test_symlink_is_rejected_before_replacing_previous_artifact(self) -> None:
        self.output.mkdir()
        previous = self.output / "XCrossMobile.ipa"
        previous.write_bytes(b"previous-good-artifact")
        (self.app / "unsafe-link").symlink_to("Info.plist")
        with patch.object(package.subprocess, "run"):
            with self.assertRaisesRegex(ValueError, "Symlink"):
                package.package_archive(self.archive, self.output, "ldid-test")
        self.assertEqual(previous.read_bytes(), b"previous-good-artifact")

    def test_windows_ambiguous_paths_fail_downstream_validation(self) -> None:
        (self.app / "Duplicate.txt").write_text("one")
        (self.app / "duplicate.txt").write_text("two")
        # Case-insensitive macOS volumes cannot create this fixture. A colon is
        # also forbidden by the actual Windows validator, on all build hosts.
        (self.app / "windows:invalid.txt").write_text("invalid on Windows")
        with patch.object(package.subprocess, "run"):
            with self.assertRaisesRegex(ValueError, "incompatible with the XCross installer"):
                package.package_archive(self.archive, self.output, "ldid-test")
        self.assertFalse((self.output / "XCrossMobile.ipa").exists())

    def test_rejects_wrong_app_identity_before_signing(self) -> None:
        with (self.app / "Info.plist").open("rb") as file:
            info = plistlib.load(file)
        info["CFBundleIdentifier"] = "com.SideStore.SideStore"
        with (self.app / "Info.plist").open("wb") as file:
            plistlib.dump(info, file)
        with patch.object(package.subprocess, "run") as signer:
            with self.assertRaises(ValueError):
                package.package_archive(self.archive, self.output, "ldid-test")
            signer.assert_not_called()

    def test_rejects_missing_helper(self) -> None:
        (self.app / "SideBackup.ipa").unlink()
        with self.assertRaises(ValueError):
            package.package_archive(self.archive, self.output, "ldid-test")

    def test_rejects_helper_zip_path_traversal(self) -> None:
        with zipfile.ZipFile(self.app / "SideBackup.ipa", "w") as helper:
            helper.writestr("../../escaped.txt", "must not be extracted")
        with self.assertRaises(ValueError):
            package.package_archive(self.archive, self.output, "ldid-test")
        self.assertFalse((self.root / "escaped.txt").exists())


if __name__ == "__main__":
    unittest.main()
