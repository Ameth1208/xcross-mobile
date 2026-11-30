"""Local build contract tests. Fixtures are not compiled apps or valid signatures."""
import argparse
from contextlib import redirect_stderr, redirect_stdout
import hashlib
import io
import json
from pathlib import Path
import plistlib
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mobile_build as build


SWIFT = "Swift version 6.4.3 (swift-6.4.3-RELEASE)\nTarget: x86_64-unknown-linux-gnu"
SDK = "Darwin SDK is installed\n  Path: /fixture/darwin.artifactbundle\n  Flavor: normal\n  Version: " + build.SDK_VERSION


def project_fixture(root):
    root.mkdir(parents=True, exist_ok=True)
    (root / "xcross-project.json").write_text(json.dumps({"schema": 1, "name": "XCross Mobile",
        "bundleIdentifier": build.BUNDLE_ID, "buildBackend": "xtool-local"}), encoding="utf-8")
    (root / "Package.swift").write_text("// swift-tools-version: 6.0\n", encoding="utf-8")
    (root / "xtool.yml").write_text("version: 1\n", encoding="utf-8")
    script = root / build.PREPARER
    script.parent.mkdir(parents=True)
    script.write_text("# fixture: not executed by these tests\n", encoding="utf-8")
    return root


def ipa_fixture(path, *, identifier=build.BUNDLE_ID, platform="iPhoneOS", native=True):
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("Payload/XCrossMobile.app/Info.plist", plistlib.dumps({
            "CFBundleIdentifier": identifier, "CFBundleVersion": "2",
            "CFBundleShortVersionString": "0.2.0", "CFBundleExecutable": "XCrossMobile",
            "CFBundleSupportedPlatforms": [platform], "MinimumOSVersion": "17.0"}))
        # A controlled Mach-O header to exercise file validation, never a native
        # compiled binary or a cryptographically valid signature.
        header = struct.pack("<IIII", 0xFEEDFACF, 0x0100000C, 0, 2) if native else b"plain text fixture"
        archive.writestr("Payload/XCrossMobile.app/XCrossMobile", header + b"fixture only")


def arguments(project, **changes):
    values = dict(project=str(project), configuration="release", output_dir=None,
                  distro=None, install=False, xcode_xip=None)
    values.update(changes)
    return argparse.Namespace(**values)


class FakeEnvironment:
    def __init__(self, project):
        self.project = project
        self.calls = []
        self.swift = SWIFT
        self.tool = "xtool 1.24.0"
        self.sdk = SDK
        self.fail_build = False
        self.fail_verify = False
        self.emit_ipa = True
        self.mutate_manifest = False

    def path(self, path):
        return str(Path(path).resolve())

    def run(self, args, **options):
        self.calls.append(("run", list(args), options))
        if args == ["swift", "--version"]:
            return self.swift
        if args[0] == "python3" and args[1].endswith("prepare-local-build.py") and "--verify" in args and self.fail_verify:
            raise build.BuildError("fixture dependency drift")
        return ""

    def xtool(self, args, **options):
        self.calls.append(("xtool", list(args), options))
        if args == ["--version"]:
            return self.tool
        if args == ["sdk", "status"]:
            return self.sdk
        if args[:2] == ["sdk", "install"]:
            self.sdk = SDK
            return ""
        if args[:2] == ["dev", "build"]:
            if self.fail_build:
                raise build.BuildError("fixture compile error")
            if self.emit_ipa:
                ipa_fixture(self.project / "xtool" / build.IPA_NAME)
            if self.mutate_manifest:
                (self.project / "xtool.yml").write_text("changed during build\n", encoding="utf-8")
        return ""

    def script(self, script, args=(), **options):
        self.calls.append(("script", [script, *args], options))
        if script == build.INSTALL_SWIFT:
            self.swift = SWIFT
        return ""


class ProjectAndToolchainTests(unittest.TestCase):
    def test_portable_source_needs_no_git_repository_or_workflow(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = project_fixture(Path(temporary))
            self.assertEqual(build.read_project(root), root)
            self.assertFalse((root / ".git").exists())
            self.assertFalse((root / ".github").exists())

    def test_remote_or_wrong_marker_is_rejected(self):
        for change in ({"schema": True}, {"schema": "1"}, {"buildBackend": "github-actions"},
                       {"bundleIdentifier": "com.other"}, {"name": "xcross mobile"}):
            with self.subTest(change=change), tempfile.TemporaryDirectory() as temporary:
                root = project_fixture(Path(temporary))
                marker = root / "xcross-project.json"
                data = json.loads(marker.read_text())
                data.update(change)
                marker.write_text(json.dumps(data), encoding="utf-8")
                with self.assertRaises(build.BuildError):
                    build.read_project(root)

    def test_missing_package_or_preparer_is_rejected(self):
        for name in ("Package.swift", "xtool.yml", build.PREPARER):
            with self.subTest(name=name), tempfile.TemporaryDirectory() as temporary:
                root = project_fixture(Path(temporary))
                (root / name).unlink()
                with self.assertRaises(build.BuildError):
                    build.read_project(root)

    def test_requires_linux_swift_64_and_pinned_xtool(self):
        self.assertEqual(build.swift_version(SWIFT), (6, 4, 3))
        for output in (SWIFT.replace("6.4.3", "6.3.3"), SWIFT.replace("linux", "windows"), "Swift failed"):
            with self.assertRaises(build.BuildError):
                build.swift_version(output)
        self.assertEqual(build.xtool_version("xtool 1.24.0\n"), "1.24.0")
        for output in ("xtool 2.0.0-beta.2", "xtool 1.24.0-dev", "xtool 1.19.0"):
            with self.assertRaises(build.BuildError):
                build.xtool_version(output)

    def test_sdk_is_checked_for_current_epoch_not_just_exit_status(self):
        self.assertEqual(build.sdk_version(SDK), build.SDK_VERSION)
        for output in ("Not installed", SDK.replace("epoch=4", "epoch=3"), SDK + "\n  Version: " + build.SDK_VERSION):
            with self.assertRaises(build.BuildError):
                build.sdk_version(output)

    def test_remote_flags_are_removed(self):
        for flag, value in (("--repo", "owner/repo"), ("--ref", "main"), ("--resume", None), ("--allow-private", None)):
            with self.subTest(flag=flag), redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit) as raised:
                    build.parser().parse_args(["build", flag] + ([value] if value else []))
                self.assertEqual(raised.exception.code, 2)

    def test_local_flags_are_passed_as_data_to_wsl(self):
        runner = mock.Mock()
        runner.run.side_effect = ["", "/mnt/c/space & [literal]"]
        with mock.patch.object(build.shutil, "which", return_value="wsl.exe"):
            environment = build.LinuxEnvironment(runner, "Ubuntu-24.04", windows=True)
        path = environment.path(Path("space & [literal]"))
        command = environment.command(["__xcm_xtool__", "sdk", "install", "/mnt/c/$literal.xip"], cwd=path)
        self.assertEqual(command[:4], ["wsl.exe", "--distribution", "Ubuntu-24.04", "--exec"])
        self.assertEqual(command[-5:], [path, "__xcm_xtool__", "sdk", "install", "/mnt/c/$literal.xip"])
        self.assertNotIn(path, command[6])  # fixed shell source never interpolates paths

    def test_shell_boundary_preserves_literal_input(self):
        if not sys.platform.startswith("linux"):
            self.skipTest("Linux shell boundary test")
        with tempfile.TemporaryDirectory() as temporary:
            marker = Path(temporary) / "should-not-exist"
            literal = "literal & [data] $(touch " + str(marker) + ")"
            environment = build.LinuxEnvironment(build.Runner())
            result = environment.run(["printf", "%s", literal], cwd=temporary)
            self.assertEqual(result, literal)
            self.assertFalse(marker.exists())


class DependencyTests(unittest.TestCase):
    def test_readonly_deps_never_install_or_authenticate(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = project_fixture(Path(temporary))
            environment = FakeEnvironment(root)
            with mock.patch.object(build, "LinuxEnvironment", return_value=environment), redirect_stdout(io.StringIO()):
                build.dependencies(arguments(root), mock.Mock())
            self.assertFalse(any(kind == "script" for kind, _, _ in environment.calls))
            self.assertFalse(any("install" in args or "auth" in args or "devices" in args for _, args, _ in environment.calls))

    def test_prepared_dependencies_reuse_toolchain_and_sdk(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = project_fixture(Path(temporary))
            environment = FakeEnvironment(root)
            with mock.patch.object(build, "LinuxEnvironment", return_value=environment), mock.patch.object(build, "install_xtool") as install, redirect_stdout(io.StringIO()):
                build.dependencies(arguments(root, install=True), mock.Mock())
            install.assert_not_called()
            scripts = [args[0] for kind, args, _ in environment.calls if kind == "script"]
            self.assertEqual(scripts, [build.INSTALL_SYSTEM])
            self.assertFalse(any(args[:2] == ["sdk", "install"] for _, args, _ in environment.calls))

    def test_imports_only_explicit_local_xip_without_auth(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = project_fixture(Path(temporary))
            xip = root / "Xcode & [local].xip"
            xip.write_bytes(b"xar!controlled fixture")
            environment = FakeEnvironment(root)
            environment.sdk = "Not installed"
            with mock.patch.object(build, "LinuxEnvironment", return_value=environment), redirect_stdout(io.StringIO()):
                build.dependencies(arguments(root, install=True, xcode_xip=str(xip)), mock.Mock())
            sdk_calls = [args for kind, args, _ in environment.calls if kind == "xtool" and args[:2] == ["sdk", "install"]]
            self.assertEqual(sdk_calls, [["sdk", "install", str(xip)]])
            self.assertFalse(any("auth" in args or "setup" in args for _, args, _ in environment.calls))

    def test_missing_sdk_does_not_claim_preparation_complete(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = project_fixture(Path(temporary))
            environment = FakeEnvironment(root)
            environment.sdk = "Not installed"
            with mock.patch.object(build, "LinuxEnvironment", return_value=environment), redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(build.BuildError, "xcode-xip"):
                    build.dependencies(arguments(root, install=True), mock.Mock())

    def test_sdk_install_requires_install_flag(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = project_fixture(Path(temporary))
            with mock.patch.object(build, "LinuxEnvironment") as environment:
                with self.assertRaisesRegex(build.BuildError, "--install"):
                    build.dependencies(arguments(root, xcode_xip="not-read.xip"), mock.Mock())
                environment.assert_not_called()

    def test_old_swift_installs_verified_pinned_toolchain(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = project_fixture(Path(temporary))
            environment = FakeEnvironment(root)
            environment.swift = SWIFT.replace("6.4.3", "6.3.1")
            with mock.patch.object(build, "LinuxEnvironment", return_value=environment), redirect_stdout(io.StringIO()):
                build.dependencies(arguments(root, install=True), mock.Mock())
            installs = [args for kind, args, _ in environment.calls if kind == "script" and args[0] == build.INSTALL_SWIFT]
            self.assertEqual(installs, [[build.INSTALL_SWIFT, build.SWIFT_VERSION]])
            self.assertIn("--verify", build.INSTALL_SWIFT)
            self.assertNotIn("--no-verify", build.INSTALL_SWIFT)

    def test_download_validates_fixed_hash_and_size(self):
        payload = b"controlled appimage bytes"
        checksum = hashlib.sha256(payload).hexdigest()
        with tempfile.TemporaryDirectory() as temporary, mock.patch.dict(build.XTOOL_ASSETS, {"fixture": (len(payload), checksum)}):
            with mock.patch.object(build.urllib.request, "urlopen", return_value=io.BytesIO(payload)) as request:
                destination = Path(temporary) / "xtool"
                build.download_xtool("fixture", destination)
                self.assertEqual(destination.read_bytes(), payload)
                self.assertEqual(request.call_args.args[0].full_url, "https://github.com/xtool-org/xtool/releases/download/1.24.0/xtool-fixture.AppImage")
            with mock.patch.object(build.urllib.request, "urlopen", return_value=io.BytesIO(b"wrong")):
                with self.assertRaises(build.BuildError):
                    build.download_xtool("fixture", Path(temporary) / "bad")

    def test_xip_requires_actual_archive_header(self):
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "Xcode.xip"
            path.write_bytes(b"download failed html")
            with self.assertRaises(build.BuildError):
                build.validate_xip(path)


class LocalBuildTests(unittest.TestCase):
    def execute(self, root, environment, **changes):
        with mock.patch.object(build, "LinuxEnvironment", return_value=environment), redirect_stdout(io.StringIO()):
            return build.run_build(arguments(root, **changes), mock.Mock())

    def test_local_build_prepares_builds_verifies_and_publishes_ipa(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = project_fixture(Path(temporary))
            environment = FakeEnvironment(root)
            result = self.execute(root, environment, configuration="debug")
            self.assertEqual(result, root / "dist" / build.IPA_NAME)
            info = build.validate_built_ipa(result)
            self.assertEqual(info["CFBundleIdentifier"], build.BUNDLE_ID)
            metadata = json.loads((result.parent / "build-manifest.json").read_text())
            self.assertEqual(metadata["backend"], "xtool-local")
            self.assertEqual(metadata["configuration"], "debug")
            self.assertEqual(metadata["sha256"], build.hash_file(result))
            self.assertTrue(metadata["requiresPersonalSigning"])
            self.assertEqual((result.parent / "SHA256SUMS").read_text(), metadata["sha256"] + "  " + build.IPA_NAME + "\n")
            commands = [args for kind, args, _ in environment.calls if kind in ("run", "xtool")]
            native = [args for args in commands if args[:2] == ["dev", "build"]]
            self.assertEqual(native, [["dev", "build", "--configuration", "debug", "--ipa"]])
            prep = [args for args in commands if args[0] == "python3" and args[1].endswith("prepare-local-build.py")]
            self.assertEqual(len(prep), 2)
            self.assertNotIn("--verify", prep[0])
            self.assertIn("--verify", prep[1])
            self.assertFalse(any(token in args for args in commands for token in ("gh", "auth", "push", "workflow", "--sign", "install")))
            self.assertFalse((root / ".xcross-build" / "local-build.lock").exists())

    def test_failed_build_preserves_previous_generated_and_published_ipa(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = project_fixture(Path(temporary))
            for folder in ("xtool", "dist"):
                (root / folder).mkdir()
                (root / folder / build.IPA_NAME).write_bytes(b"previous " + folder.encode())
            environment = FakeEnvironment(root)
            environment.fail_build = True
            with self.assertRaises(build.BuildError):
                self.execute(root, environment)
            self.assertEqual((root / "xtool" / build.IPA_NAME).read_bytes(), b"previous xtool")
            self.assertEqual((root / "dist" / build.IPA_NAME).read_bytes(), b"previous dist")

    def test_success_code_without_new_ipa_cannot_reuse_stale_artifact(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = project_fixture(Path(temporary))
            generated = root / "xtool" / build.IPA_NAME
            ipa_fixture(generated)
            previous = generated.read_bytes()
            environment = FakeEnvironment(root)
            environment.emit_ipa = False
            with self.assertRaises(build.BuildError):
                self.execute(root, environment)
            self.assertEqual(generated.read_bytes(), previous)
            self.assertFalse((root / "dist" / build.IPA_NAME).exists())

    def test_dependency_or_manifest_drift_prevents_publication(self):
        for option in ("fail_verify", "mutate_manifest"):
            with self.subTest(option=option), tempfile.TemporaryDirectory() as temporary:
                root = project_fixture(Path(temporary))
                environment = FakeEnvironment(root)
                setattr(environment, option, True)
                with self.assertRaises(build.BuildError):
                    self.execute(root, environment)
                self.assertFalse((root / "dist" / build.IPA_NAME).exists())

    def test_output_path_and_configuration_are_local(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = project_fixture(Path(temporary))
            result = self.execute(root, FakeEnvironment(root), output_dir="build & [result]")
            self.assertEqual(result, root / "build & [result]" / build.IPA_NAME)

    def test_concurrent_build_refuses_without_deleting_existing_lock(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = project_fixture(Path(temporary))
            with build.build_lock(root):
                with self.assertRaises(build.BuildError):
                    with build.build_lock(root):
                        self.fail("overlapping lock accepted")
                self.assertTrue((root / ".xcross-build" / "local-build.lock").exists())
            self.assertFalse((root / ".xcross-build" / "local-build.lock").exists())

    def test_invalid_native_output_is_refused(self):
        for options in ({"identifier": "com.other"}, {"platform": "iPhoneSimulator"}, {"native": False}):
            with self.subTest(options=options), tempfile.TemporaryDirectory() as temporary:
                path = Path(temporary) / build.IPA_NAME
                ipa_fixture(path, **options)
                with self.assertRaises(build.BuildError):
                    build.validate_built_ipa(path)

    def test_publisher_rolls_back_on_second_replace_failure(self):
        with tempfile.TemporaryDirectory() as temporary:
            folder, output = Path(temporary) / "new", Path(temporary) / "out"
            folder.mkdir(); output.mkdir()
            for name in (build.IPA_NAME, "SHA256SUMS"):
                (folder / name).write_bytes(b"new " + name.encode())
                (output / name).write_bytes(b"old " + name.encode())
            actual_replace = build.os.replace
            calls = 0
            def failing_replace(source, target):
                nonlocal calls
                calls += 1
                if calls == 2:
                    raise OSError("fixture replacement failed")
                return actual_replace(source, target)
            with mock.patch.object(build.os, "replace", side_effect=failing_replace):
                with self.assertRaises(OSError):
                    build.publish_artifact(folder, output)
            for name in (build.IPA_NAME, "SHA256SUMS"):
                self.assertEqual((output / name).read_bytes(), b"old " + name.encode())


if __name__ == "__main__":
    unittest.main()
