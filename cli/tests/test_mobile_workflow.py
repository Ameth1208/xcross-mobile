import hashlib
import importlib.util
import json
from pathlib import Path
import plistlib
import stat
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import zipfile


PROJECT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(PROJECT / "cli"))
import mobile_workflow as mobile

spec = importlib.util.spec_from_file_location("integrate_xcm", PROJECT / "integration" / "integrate_xcm.py")
integration = importlib.util.module_from_spec(spec)
spec.loader.exec_module(integration)


def app_info():
    return {
        "CFBundleIdentifier": "com.xcross.mobile", "CFBundleExecutable": "XCrossMobile",
        "CFBundleVersion": "1", "CFBundleShortVersionString": "0.1.0",
    }


def make_ipa(path, extras=()):
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("Payload/XCrossMobile.app/Info.plist", plistlib.dumps(app_info(), fmt=plistlib.FMT_BINARY))
        entry = zipfile.ZipInfo("Payload/XCrossMobile.app/XCrossMobile")
        entry.create_system = 3
        entry.external_attr = (stat.S_IFREG | 0o755) << 16
        archive.writestr(entry, b"fixture executable bytes")
        for name, data in extras:
            archive.writestr(name, data)


class ArchiveTests(unittest.TestCase):
    def test_prepare_preserves_source_executable_and_mode(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source, prepared = root / "input.ipa", root / "prepared.ipa"
            make_ipa(source)
            original_hash = hashlib.sha256(source.read_bytes()).digest()
            mobile.prepare_mobile_ipa(source, prepared, "TEST-DEVICE-1234")
            self.assertEqual(hashlib.sha256(source.read_bytes()).digest(), original_hash)
            with zipfile.ZipFile(source) as before, zipfile.ZipFile(prepared) as after:
                executable = "Payload/XCrossMobile.app/XCrossMobile"
                self.assertEqual(before.read(executable), after.read(executable))
                self.assertEqual(before.getinfo(executable).external_attr, after.getinfo(executable).external_attr)
                info = plistlib.loads(after.read("Payload/XCrossMobile.app/Info.plist"))
                self.assertEqual(info["ALTDeviceID"], "TEST-DEVICE-1234")
                self.assertEqual(info["XCrossBootstrapVersion"], 1)
                self.assertNotIn("RootPrivateKey", info)

    def test_rejects_zip_traversal_and_windows_aliases(self):
        for name in ("Payload/../../escape", "/absolute", "C:/escape", "Payload\\escape", "Payload/name. /escape"):
            with self.subTest(name=name), tempfile.TemporaryDirectory() as temporary:
                path = Path(temporary) / "input.ipa"
                make_ipa(path, [(name, b"no")])
                with self.assertRaises(mobile.MobileError):
                    mobile.validate_ipa(path)

    def test_rejects_symlinks(self):
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "input.ipa"
            link = zipfile.ZipInfo("Payload/XCrossMobile.app/link")
            link.create_system = 3
            link.external_attr = (stat.S_IFLNK | 0o777) << 16
            make_ipa(path, [(link, b"/outside")])
            with self.assertRaises(mobile.MobileError):
                mobile.validate_ipa(path)

    def test_rejects_case_collisions_and_second_main_app(self):
        for extra in (
            ("Payload/XCrossMobile.app/info.plist", b"duplicate"),
            ("Payload/Other.app/Info.plist", plistlib.dumps(app_info())),
        ):
            with self.subTest(extra=extra[0]), tempfile.TemporaryDirectory() as temporary:
                path = Path(temporary) / "input.ipa"
                make_ipa(path, [extra])
                with self.assertRaises(mobile.MobileError):
                    mobile.validate_ipa(path)

    def test_never_overwrites_existing_output(self):
        with tempfile.TemporaryDirectory() as temporary:
            source, destination = Path(temporary) / "input.ipa", Path(temporary) / "output.ipa"
            make_ipa(source)
            destination.write_bytes(b"existing")
            with self.assertRaises(FileExistsError):
                mobile.prepare_mobile_ipa(source, destination, "TEST-DEVICE-1234")
            self.assertEqual(destination.read_bytes(), b"existing")


class PairingTests(unittest.TestCase):
    device = {"UniqueDeviceID": "TEST-DEVICE-1234", "WiFiAddress": "00:00:00:00:00:00"}

    def record(self):
        record = {key: b"test fixture, never a real key" for key in mobile.LOCKDOWN_KEYS}
        record.update(UDID=self.device["UniqueDeviceID"], WiFiMACAddress=self.device["WiFiAddress"], HostID="TEST-HOST", SystemBUID="TEST-SYSTEM")
        return record

    def test_adds_only_observed_udid_and_wifi(self):
        record = self.record()
        del record["UDID"]
        del record["WiFiMACAddress"]
        data, mode = mobile.pairing_payload(plistlib.dumps(record, fmt=plistlib.FMT_BINARY), self.device)
        self.assertEqual(mode, "lockdown")
        parsed = plistlib.loads(data)
        self.assertEqual(parsed["UDID"], self.device["UniqueDeviceID"])
        self.assertEqual(parsed["WiFiMACAddress"], self.device["WiFiAddress"])
        self.assertTrue(data.startswith(b"<?xml"))

    def test_refuses_other_phone(self):
        record = self.record()
        record["UDID"] = "OTHER-DEVICE-1234"
        with self.assertRaisesRegex(mobile.MobileError, "otro iPhone"):
            mobile.pairing_payload(plistlib.dumps(record), self.device)

    def test_refuses_partial_and_ambiguous_records(self):
        record = self.record()
        del record["HostPrivateKey"]
        with self.assertRaises(mobile.MobileError):
            mobile.pairing_payload(plistlib.dumps(record), self.device)
        record = self.record()
        record.update(private_key=b"fixture", public_key=b"fixture", identifier="test")
        with self.assertRaises(mobile.MobileError):
            mobile.pairing_payload(plistlib.dumps(record), self.device)

    def test_remote_pairing_is_not_mistaken_for_lockdown(self):
        record = {"private_key": b"fixture", "public_key": b"fixture", "identifier": "TEST-HOST"}
        data, mode = mobile.pairing_payload(plistlib.dumps(record), self.device)
        self.assertEqual(mode, "remote")
        self.assertEqual(plistlib.loads(data), record)

    def test_normalizes_official_pair_host_identity_and_verifies_peer(self):
        record = {"private_key": b"fixture", "public_key": b"fixture", "host_identifier": "TEST-HOST", "peer_udid": self.device["UniqueDeviceID"]}
        data, mode = mobile.pairing_payload(plistlib.dumps(record), self.device, require_remote_device=True)
        parsed = plistlib.loads(data)
        self.assertEqual(mode, "remote")
        self.assertEqual(parsed["identifier"], record["host_identifier"])
        self.assertEqual(parsed["host_identifier"], record["host_identifier"])
        self.assertEqual(parsed["private_key"], record["private_key"])
        record["peer_udid"] = "OTHER-DEVICE"
        with self.assertRaises(mobile.MobileError):
            mobile.pairing_payload(plistlib.dumps(record), self.device, require_remote_device=True)

    def test_generated_remote_record_requires_observed_peer(self):
        record = {"private_key": b"fixture", "public_key": b"fixture", "host_identifier": "TEST-HOST"}
        with self.assertRaises(mobile.MobileError):
            mobile.pairing_payload(plistlib.dumps(record), self.device, require_remote_device=True)

    def test_remote_identity_conflict_is_rejected(self):
        record = {"private_key": b"fixture", "public_key": b"fixture", "host_identifier": "TEST-HOST", "identifier": "DIFFERENT"}
        with self.assertRaises(mobile.MobileError):
            mobile.pairing_payload(plistlib.dumps(record), self.device)

    def test_auto_selects_remote_for_ios27(self):
        self.assertEqual(mobile.resolved_pairing_mode("auto", "27.0"), "remote")
        self.assertEqual(mobile.resolved_pairing_mode("auto", "26.4"), "lockdown")
        self.assertEqual(mobile.resolved_pairing_mode("lockdown", "27.0"), "lockdown")
        with self.assertRaises(mobile.MobileError):
            mobile.resolved_pairing_mode("auto", None)

    def test_pair_record_path_uses_only_unambiguous_cli_receipt(self):
        with tempfile.TemporaryDirectory() as temporary:
            expected = Path(temporary) / "pairing file.plist"
            line = "Pairing record written to " + str(expected)
            self.assertEqual(mobile.remote_record_path(["Waiting...\n", line]), expected)
            with self.assertRaises(mobile.MobileError):
                mobile.remote_record_path([line, line])
        with self.assertRaises(mobile.MobileError):
            mobile.remote_record_path(["Pairing record written to relative.plist"])

    def test_invalid_xml_is_actionable(self):
        with self.assertRaises(mobile.MobileError):
            mobile.pairing_payload(b"<?xml broken", self.device)


class InstallationTests(unittest.TestCase):
    def test_desktop_prefixes_and_mobile_team_suffixes(self):
        original = "com.xcross.mobile"
        for identifier in (
            original, "XCR-12345678." + original, "XTL-12345678." + original,
            original + ".A1B2C3D4E5", "XCR-12345678." + original + ".A1B2C3D4E5",
        ):
            with self.subTest(identifier=identifier):
                self.assertTrue(mobile.signing_identity_matches(identifier, original))
                expected = app_info()
                actual = dict(expected, CFBundleIdentifier=identifier)
                self.assertEqual(mobile.installed_identity({identifier: actual}, expected), identifier)
        for identifier in (original + ".AltWidget", original + ".SideBackup", original + ".arbitrary", original + "-other"):
            with self.subTest(identifier=identifier):
                self.assertFalse(mobile.signing_identity_matches(identifier, original))

    def test_prefix_and_exact_build_are_required(self):
        expected = app_info()
        installed = dict(expected, CFBundleIdentifier="TEAM.com.xcross.mobile")
        self.assertEqual(mobile.installed_identity({installed["CFBundleIdentifier"]: installed}, expected), installed["CFBundleIdentifier"])
        with self.assertRaises(mobile.MobileError):
            mobile.installed_identity({"com.xcross.mobile": dict(expected, CFBundleVersion="0")}, expected)

    def test_ambiguous_installation_never_gets_pairing(self):
        expected = app_info()
        apps = {key: dict(expected, CFBundleIdentifier=key) for key in ("TEAM1.com.xcross.mobile", "TEAM2.com.xcross.mobile")}
        with self.assertRaises(mobile.MobileError):
            mobile.installed_identity(apps, expected)

    def test_native_install_always_requests_real_resign(self):
        workflow = mobile.Workflow.__new__(mobile.Workflow)
        workflow.args = SimpleNamespace(backend="xcross")
        workflow.udid = "TEST-DEVICE-1234"
        with patch.object(workflow, "xcm") as command:
            workflow.sign_install(Path("odd & file.ipa"))
        arguments = command.call_args.args
        self.assertIn("--resign", arguments)
        self.assertIn("odd & file.ipa", arguments)

    def test_failed_process_never_reports_success_or_prints_secret(self):
        response = subprocess.CompletedProcess(["tool"], 1, "secret credential", "secret key")
        with patch.object(mobile.subprocess, "run", return_value=response):
            with self.assertRaises(mobile.MobileError) as raised:
                mobile.run_checked(["tool", "filename with & characters"], private=True)
        self.assertNotIn("secret", str(raised.exception))


class IntegrationTests(unittest.TestCase):
    def specification(self):
        original, patched = "base\n", "base\naddition\n"
        return {"name": "example", "original_sha256": integration.digest(original), "patched_sha256": integration.digest(patched), "changes": [{"old": "base\n", "new": patched}]}

    def test_patch_is_idempotent_and_handles_crlf(self):
        spec = self.specification()
        once = integration.patched_text(b"base\r\n", spec)
        self.assertEqual(integration.patched_text(once.encode(), spec), once)

    def test_changed_upstream_is_refused(self):
        with self.assertRaises(integration.IntegrationError):
            integration.patched_text(b"user edit\n", self.specification())

    def upgrade_specification(self):
        spec = self.specification()
        previous = "base\nprevious addition\n"
        spec["upgrades"] = [{
            "from_release": "0.1.0", "from_sha256": integration.digest(previous),
            "changes": [{"old": "previous addition", "new": "addition"}],
        }]
        return spec, previous

    def test_recognized_previous_installation_upgrades_and_is_idempotent(self):
        spec, previous = self.upgrade_specification()
        upgraded = integration.patched_text(previous.replace("\n", "\r\n").encode(), spec)
        self.assertEqual(upgraded, integration.patched_text(b"base\n", spec))
        self.assertEqual(integration.patched_text(upgraded.encode(), spec), upgraded)

    def test_previous_installation_with_local_edit_is_not_overwritten(self):
        spec, previous = self.upgrade_specification()
        with self.assertRaises(integration.IntegrationError):
            integration.patched_text((previous + "user customization\n").encode(), spec)

    def test_upgrade_still_requires_exact_result_hash(self):
        spec, previous = self.upgrade_specification()
        spec["upgrades"][0]["changes"][0]["new"] = "unexpected change"
        with self.assertRaises(integration.IntegrationError):
            integration.patched_text(previous.encode(), spec)

    def test_ambiguous_upgrade_is_refused(self):
        spec, previous = self.upgrade_specification()
        spec["upgrades"] *= 2
        with self.assertRaises(integration.IntegrationError):
            integration.patched_text(previous.encode(), spec)

    def test_manifest_recognizes_delivered_v010_hashes(self):
        manifest = json.loads(integration.MANIFEST.read_text(encoding="utf-8"))
        previous = {
            "windows-cli.ps1": "2c7d7912e6ab0a207e602fe7e0c83686016b22406356bde118e86487ecf45029",
            "install.ps1": "0dac5db93f0a5bc7df1a3fd9c1eb59176348a9689aaa638d54aeba5a4b21e677",
            "xcm-install.ps1": "58ee4f35bdf17f3a395465e237efdf8e5029feb2a80b40d5b50c5273700310d6",
        }
        for specification in manifest["files"]:
            if specification["name"] in previous:
                with self.subTest(name=specification["name"]):
                    self.assertIn(previous[specification["name"]], [item["from_sha256"] for item in specification["upgrades"]])

    def test_manifest_recognizes_delivered_v011_cli_and_remote_helper(self):
        manifest = json.loads(integration.MANIFEST.read_text(encoding="utf-8"))
        previous = {
            "windows-cli.ps1": "3e4c730c0bc76a49d347cd58fcfcf0e67dbd6defc06c4b5d7570cc916c9b3b2f",
            "install.ps1": "8e768e288ffcaea4602f9c3a9093c1e2182194ddef58cf943276a3d9774a4875",
            "xcm-install.ps1": "184a7eee8d58d52847043f035b24d07a3f3c72738b0dbc665025644bef40be4f",
        }
        for specification in manifest["files"]:
            if specification["name"] in previous:
                accepted = [specification["patched_sha256"]] + [item["from_sha256"] for item in specification.get("upgrades", [])]
                with self.subTest(name=specification["name"]):
                    self.assertIn(previous[specification["name"]], accepted)
        self.assertIn("4b1dd34496a9478f2707cff847a9abcc08b6d3f0d46842f71ab8decbfe8157e8", manifest["helper_previous_sha256"]["mobile_build.py"])

    def plan_fixture(self, temporary):
        folder = Path(temporary)
        project, destination = folder / "source", folder / "installed"
        (project / "cli").mkdir(parents=True)
        destination.mkdir()
        for name in ("mobile_workflow.py", "mobile_build.py", "xcm-mobile.ps1"):
            (project / "cli" / name).write_text("# current helper\n", encoding="utf-8")
            (destination / name).write_text("# current helper\n", encoding="utf-8")
        (destination / "example").write_text("base\n", encoding="utf-8")
        manifest = folder / "manifest.json"
        manifest.write_text(json.dumps({
            "files": [self.specification()],
            "helper_previous_sha256": {"mobile_workflow.py": [integration.digest("# previous helper\n")]},
        }), encoding="utf-8")
        return manifest, project, destination

    def test_unknown_helper_edits_refuse_entire_plan_before_writing(self):
        with tempfile.TemporaryDirectory() as temporary:
            manifest, project, destination = self.plan_fixture(temporary)
            custom = destination / "mobile_workflow.py"
            custom.write_bytes(b"# user customized helper\n")
            with patch.object(integration, "MANIFEST", manifest), patch.object(integration, "PROJECT", project):
                with self.assertRaisesRegex(integration.IntegrationError, "mobile_workflow.py"):
                    integration.plan_changes(destination)
            self.assertEqual((destination / "example").read_bytes(), b"base\n")
            self.assertEqual(custom.read_bytes(), b"# user customized helper\n")

    def test_recognized_previous_helper_can_be_upgraded(self):
        with tempfile.TemporaryDirectory() as temporary:
            manifest, project, destination = self.plan_fixture(temporary)
            (destination / "mobile_workflow.py").write_bytes(b"# previous helper\r\n")
            with patch.object(integration, "MANIFEST", manifest), patch.object(integration, "PROJECT", project):
                planned = integration.plan_changes(destination)
            self.assertEqual(planned["mobile_workflow.py"], b"# current helper\n")
            self.assertNotIn("mobile_build.py", planned)

    def test_current_helpers_with_crlf_do_not_need_replacement(self):
        with tempfile.TemporaryDirectory() as temporary:
            manifest, project, destination = self.plan_fixture(temporary)
            (destination / "mobile_build.py").write_bytes(b"# current helper\r\n")
            with patch.object(integration, "MANIFEST", manifest), patch.object(integration, "PROJECT", project):
                planned = integration.plan_changes(destination)
            self.assertNotIn("mobile_build.py", planned)

    def test_atomic_install_rolls_back_on_copy_failure(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "first.txt").write_bytes(b"original")
            real_replace = integration.os.replace
            calls = 0
            def fail_second(source, destination):
                nonlocal calls
                calls += 1
                if calls == 2:
                    raise OSError("fixture failure")
                return real_replace(source, destination)
            with patch.object(integration.os, "replace", side_effect=fail_second):
                with self.assertRaises(OSError):
                    integration.apply_changes(root, {"first.txt": b"replacement", "second.txt": b"new"})
            self.assertEqual((root / "first.txt").read_bytes(), b"original")
            self.assertFalse((root / "second.txt").exists())


if __name__ == "__main__":
    unittest.main()
