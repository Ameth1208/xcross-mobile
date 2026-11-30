"""Offline regression checks for the local dependency preparation contract."""
import importlib.util
import json
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location("prepare_local_build", ROOT / "scripts/xcross/prepare-local-build.py")
prepare = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(prepare)


class PreparationTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.project = Path(temporary.name)
        self.pins, self.source_hash = prepare.load_pins(ROOT)

    def test_changed_source_lock_is_rejected(self):
        lock = json.loads((ROOT / "upstream.lock.json").read_text())
        (self.project / "upstream.lock.json").write_text(json.dumps(lock))
        source = ROOT / lock["swiftPackageLock"]["path"]
        destination = self.project / lock["swiftPackageLock"]["path"]
        destination.parent.mkdir(parents=True)
        destination.write_bytes(source.read_bytes() + b" ")
        with self.assertRaisesRegex(prepare.PreparationError, "lock de procedencia"):
            prepare.load_pins(self.project)

    def test_anisette_patch_changes_only_the_reviewed_condition(self):
        original = b'// fixture\n#if canImport(Darwin)\nlet backend = "Unicorn"\n#else\nlet backend = "unicorn"\n#endif\n'
        with patch.object(prepare, "ANISETTE_MANIFEST_SHA256", prepare.sha256(original)):
            result = prepare.patch_anisette_manifest(original)
        self.assertEqual(result.decode(), original.decode().replace(prepare.ANISETTE_OLD, prepare.ANISETTE_NEW))
        self.assertIn(b"canImport(Darwin) || os(Linux)", result)

    def test_anisette_patch_refuses_changed_source_or_two_matching_conditions(self):
        with self.assertRaisesRegex(prepare.PreparationError, "revisión auditada"):
            prepare.patch_anisette_manifest(b"unexpected upstream source")
        ambiguous = (prepare.ANISETTE_OLD * 2).encode()
        with patch.object(prepare, "ANISETTE_MANIFEST_SHA256", prepare.sha256(ambiguous)):
            with self.assertRaisesRegex(prepare.PreparationError, "exactamente una"):
                prepare.patch_anisette_manifest(ambiguous)

    def test_mirror_preserves_external_product_name_case(self):
        # Lowercasing this last URL component made SideSign's by-name dependency
        # declarations fail under the real Swift 6.4.3 package resolver.
        mirrors = prepare.expected_mirrors(self.project, self.pins)
        mapping = {item["original"]: item["mirror"] for item in mirrors["object"]}
        self.assertTrue(mapping["https://github.com/mahee96/CodeSignKit.git"].endswith("/CodeSignKit.git"))
        self.assertTrue(mapping["https://github.com/mahee96/AnisetteKit.git"].endswith("/AnisetteKit.git"))
        self.assertEqual(mapping["https://github.com/mahee96/CodeSignKit"],
                         mapping["https://github.com/mahee96/CodeSignKit.git"])

    def test_existing_unrelated_mirrors_are_preserved(self):
        file = self.project / ".swiftpm/configuration/mirrors.json"
        file.parent.mkdir(parents=True)
        original = b'{"version":1,"object":[{"original":"private-source","mirror":"private-mirror"}]}'
        file.write_bytes(original)
        with self.assertRaisesRegex(prepare.PreparationError, "otros mirrors"):
            prepare.configure_mirrors(self.project, self.pins)
        self.assertEqual(file.read_bytes(), original)

    def test_portable_resolution_keeps_only_active_original_urls(self):
        prepare.write_portable_resolution(self.project, self.pins)
        data = json.loads((self.project / "Package.resolved").read_text())
        self.assertEqual(len(data["pins"]), 8)
        self.assertTrue(all(pin["location"].startswith("https://github.com/") for pin in data["pins"]))
        self.assertNotIn(str(self.project), (self.project / "Package.resolved").read_text())
        prepare.verify_resolved(self.project, self.pins)

    def test_resolved_revision_drift_and_duplicates_are_rejected(self):
        prepare.write_portable_resolution(self.project, self.pins)
        file = self.project / "Package.resolved"
        original = json.loads(file.read_text())
        changed = json.loads(file.read_text())
        changed["pins"][0]["state"]["revision"] = "0" * 40
        file.write_text(json.dumps(changed))
        with self.assertRaisesRegex(prepare.PreparationError, "otra revisión"):
            prepare.verify_resolved(self.project, self.pins)
        original["pins"].append(original["pins"][0])
        file.write_text(json.dumps(original))
        with self.assertRaisesRegex(prepare.PreparationError, "duplicada"):
            prepare.verify_resolved(self.project, self.pins)

    def test_edited_anisette_can_be_absent_from_resolved_but_core_packages_cannot(self):
        prepare.write_portable_resolution(self.project, self.pins)
        file = self.project / "Package.resolved"
        data = json.loads(file.read_text())
        data["pins"] = [pin for pin in data["pins"] if pin["identity"] != "anisettekit"]
        file.write_text(json.dumps(data))
        prepare.verify_resolved(self.project, self.pins)
        data["pins"] = data["pins"][1:]
        file.write_text(json.dumps(data))
        with self.assertRaisesRegex(prepare.PreparationError, "incompletas"):
            prepare.verify_resolved(self.project, self.pins)

    def test_local_bundle_rejects_legacy_storyboards_and_missing_usb_sharing(self):
        directory = self.project / "Mobile/Resources"
        directory.mkdir(parents=True)
        file = directory / "Info.plist"
        info = plistlib.loads((ROOT / "Mobile/Resources/Info.plist").read_bytes())
        file.write_bytes(plistlib.dumps(info))
        prepare.validate_resources(self.project)
        info["UIMainStoryboardFile"] = "Main"
        file.write_bytes(plistlib.dumps(info))
        with self.assertRaisesRegex(prepare.PreparationError, "storyboards"):
            prepare.validate_resources(self.project)
        del info["UIMainStoryboardFile"]
        info["UIFileSharingEnabled"] = False
        file.write_bytes(plistlib.dumps(info))
        with self.assertRaisesRegex(prepare.PreparationError, "bootstrap USB"):
            prepare.validate_resources(self.project)


if __name__ == "__main__":
    unittest.main()
