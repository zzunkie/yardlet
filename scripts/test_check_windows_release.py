#!/usr/bin/env python3
"""Unit tests for scripts/check-windows-release.py, with made-up files in a folder of their own."""
import hashlib
import importlib.machinery
import importlib.util
import json
import os
import pathlib
import struct
import tempfile
import unittest
import zipfile

SCRIPT_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "check-windows-release.py")
loader = importlib.machinery.SourceFileLoader("check_windows_release", SCRIPT_PATH)
spec = importlib.util.spec_from_loader("check_windows_release", loader)
release = importlib.util.module_from_spec(spec)
loader.exec_module(release)

FEED_ADDRESS = "https://github.com/zzunkie/yardlet"
COMMIT = "a" * 40
SIGN_INS = {"YardletGitHubOAuthClientID": "made-up", "YardletGoogleOAuthClientID": "made-up"}


def program(signed=True):
    data = bytearray(512)
    data[:2] = b"MZ"
    struct.pack_into("<I", data, 0x3C, 128)
    data[128:132] = b"PE\0\0"
    struct.pack_into("<H", data, 152, 0x20B)
    if signed:
        struct.pack_into("<II", data, 152 + 112 + 32, 400, 64)
    return bytes(data)


class WindowsReleaseTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = pathlib.Path(folder.name)

    def make(self, version="0.12.0", app=None, zipped=None, setup_package=None, signed=True):
        files = {"NativeHarnessClient.exe": program(signed), "yardlet-mcp.exe": program(), "YardletUpdateFeed": FEED_ADDRESS,
                 "YardletRelayURL": "https://relay.example.test", "YardletSignIns.json": json.dumps(SIGN_INS), "commit.txt": COMMIT,
                 **(app or {})}
        files = {name: data for name, data in files.items() if data is not None}
        package = self.folder / f"YardletApp-{version}-full.nupkg"
        with zipfile.ZipFile(package, "w") as archive:
            for name, data in files.items():
                archive.writestr(f"lib/app/{name}", data)
            for name in ("Squirrel.exe", "Yardlet_ExecutionStub.exe"):
                archive.writestr(f"lib/app/{name}", b"stub")
        with zipfile.ZipFile(self.folder / release.PORTABLE, "w") as archive:
            for name in release.ONLY_IN_ZIP:
                archive.writestr(name, b"")
            for name, data in {**files, **(zipped or {})}.items():
                archive.writestr(f"current/{name}", data)
        (self.folder / release.SETUP).write_bytes(program(signed) + (setup_package or package.read_bytes()) + b"signature")
        self.feed([package])

    def feed(self, packages, **changes):
        assets = []
        for path in packages:
            data = path.read_bytes()
            assets.append({"PackageId": "YardletApp", "Version": path.name.removeprefix("YardletApp-").removesuffix("-full.nupkg"),
                           "Type": "Full", "FileName": path.name, "SHA256": hashlib.sha256(data).hexdigest().upper(),
                           "Size": len(data), **changes})
        (self.folder / release.FEED).write_text(json.dumps({"Assets": assets}), encoding="utf-8-sig")

    def problems(self, version="0.12.0"):
        check = release.Check(self.folder, version, FEED_ADDRESS)
        self.assertEqual(check.run(), not check.problems)
        return check.problems

    def assertOnly(self, part, problems):
        self.assertEqual(len(problems), 1, problems)
        self.assertIn(part, problems[0])

    def test_a_whole_set_passes_with_or_without_microsoft(self):
        self.make()
        self.assertEqual(self.problems(), [])
        self.make(app={"YardletSignIns.json": json.dumps({**SIGN_INS, "YardletMicrosoftOAuthClientID": "made-up"})})
        self.assertEqual(self.problems(), [])

    def test_microsoft_cannot_replace_github_or_google(self):
        for name in ("GitHub", "Google"):
            with self.subTest(missing=name):
                ids = {**SIGN_INS, "YardletMicrosoftOAuthClientID": "made-up"}
                del ids[f"Yardlet{name}OAuthClientID"]
                self.make(app={"YardletSignIns.json": json.dumps(ids)})
                self.assertEqual(self.problems(), [f"the app has no sign-in for {name}"])

    def test_a_missing_file_is_named(self):
        for name in (release.SETUP, release.PORTABLE, release.FEED):
            with self.subTest(name):
                self.make()
                (self.folder / name).unlink()
                self.assertIn(f"{name} is missing", self.problems())

    def test_the_package_the_feed_names_is_there_and_whole(self):
        self.make()
        package = self.folder / "YardletApp-0.12.0-full.nupkg"
        data = package.read_bytes()
        self.feed([package], SHA256="0" * 64)
        self.assertOnly("another SHA-256", self.problems())
        self.feed([package], Size=1)
        self.assertOnly("bytes", self.problems())
        self.feed([package])
        package.unlink()
        self.assertOnly("which is missing", self.problems())
        package.write_bytes(data)
        (self.folder / "YardletApp-0.11.0-delta.nupkg").write_bytes(b"old")
        self.assertOnly("YardletApp-0.11.0-delta.nupkg isn't named", self.problems())

    def test_another_version_or_a_test_version_is_refused(self):
        self.make("0.11.0")
        self.assertOnly("is 0.11.0, not 0.12.0", self.problems())
        self.assertEqual(self.problems("0.11.0"), [], "a release that carries the last Windows version again")
        (self.folder / "YardletApp-0.11.0-full.nupkg").unlink()
        self.make("0.0.1-ci.1")
        self.assertOnly("a test version", self.problems())

    def test_the_app_needs_its_feed_relay_and_sign_ins(self):
        for name, value, words in [("YardletUpdateFeed", None, "no update feed"), ("YardletUpdateFeed", "C:\\feed", "looks for updates at"),
                                   ("YardletRelayURL", None, "no relay"), ("YardletRelayURL", "ws://127.0.0.1:8787", "no relay"),
                                   ("yardlet-mcp.exe", None, "has no yardlet-mcp.exe"), ("commit.txt", None, "which commit"),
                                   ("YardletSignIns.json", None, "no sign-in for GitHub and Google")]:
            with self.subTest(words):
                self.make(app={name: value})
                self.assertOnly(words, self.problems())

    def test_the_installer_and_the_zip_hold_the_same_build(self):
        self.make(zipped={"yardlet-mcp.exe": b"another build"})
        self.assertOnly("yardlet-mcp.exe", self.problems())
        self.make(setup_package=b"another build")
        self.assertOnly("installs another build", self.problems())
        self.make()
        setup = self.folder / release.SETUP
        data = bytearray(setup.read_bytes())
        data[-20] ^= 1
        setup.write_bytes(bytes(data))
        self.assertOnly("installs another build", self.problems())

    def test_a_build_of_another_commit_is_a_warning(self):
        self.make()
        for commit, warned in ((None, 0), (COMMIT, 0), ("b" * 40, 1)):
            with self.subTest(commit):
                check = release.Check(self.folder, "0.12.0", FEED_ADDRESS, commit)
                self.assertTrue(check.run())
                self.assertEqual(len(check.warnings), warned)
        self.assertIn(COMMIT, check.warnings[0])

    def test_a_missing_signature_is_a_warning(self):
        self.make(signed=False)
        check = release.Check(self.folder, "0.12.0", FEED_ADDRESS)
        self.assertTrue(check.run())
        self.assertEqual(len(check.warnings), 2)


if __name__ == "__main__":
    unittest.main()
