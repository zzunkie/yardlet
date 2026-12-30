#!/usr/bin/env python3
"""Checks the Windows files of a release before it is published.

    python3 -I scripts/check-windows-release.py FOLDER --version 0.12.0 [--commit SHA] [--repository ADDRESS]

FOLDER holds what the draft release carries for Windows: the installer, the portable zip, the feed
releases.win.json and the package the feed names (docs/PLATFORM_PORTABILITY.md, "Installing and updating the
Windows app"). Installed copies read the feed and download what it names, so a missing, stale or mixed-up file
stops every copy's updates, and nothing else notices. --version is the Windows version the release carries: its
own, or the last one when it brings no new Windows version. --commit is the commit the release's tag names.

It fails when a file is missing or not named by the feed, when a size or checksum differs, when the version is
another one or a test version, when the installer or the zip holds another package than the feed's, and when the
app inside has no update feed, no relay, lacks a sign-in or doesn't say which commit it was built from (pack.ps1
-Release writes it). A missing signature is only a warning, and so is another commit than the release's: the last
Windows version is carried again on purpose, and the notes should name the commit of a build made later.

Standard library only, so CI runs it without installing anything.
"""

import argparse
import hashlib
import json
import mmap
import os
import pathlib
import re
import struct
import sys
import zipfile

SETUP = "YardletApp-win-Setup.exe"
PORTABLE = "YardletApp-win-Portable.zip"
FEED = "releases.win.json"
PACKAGE_ID = "YardletApp"
APP = "NativeHarnessClient.exe"
PROGRAMS = (APP, "yardlet-mcp.exe")
SIGN_INS = ("GitHub", "Google", "Microsoft")
ONLY_IN_PACKAGE = re.compile(r"Squirrel\.exe|.*_ExecutionStub\.exe")
ONLY_IN_ZIP = (".portable", "Update.exe", "Yardlet.exe")


def version_number(text):
    match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", text or "")
    return tuple(int(part) for part in match.groups()) if match else None


def is_signed(data):
    """Whether a Windows program carries an Authenticode signature: its certificate table isn't empty."""
    header = struct.unpack_from("<I", data, 0x3C)[0]
    if data[header:header + 4] != b"PE\0\0":
        return False
    optional = header + 24
    directories = optional + (112 if struct.unpack_from("<H", data, optional)[0] == 0x20B else 96)
    return struct.unpack_from("<II", data, directories + 4 * 8)[1] > 0


def files_under(archive, folder):
    names = {}
    for entry in archive.infolist():
        name = entry.filename.replace("\\", "/")
        if name.startswith(folder) and not name.endswith("/"):
            names[name[len(folder):]] = entry
    return names


class Check:
    def __init__(self, folder, version, repository, commit=None):
        self.folder, self.version, self.repository, self.commit = pathlib.Path(folder), version, repository, commit
        self.built_from = None
        self.problems, self.warnings = [], []

    def run(self):
        names = {path.name for path in self.folder.iterdir() if path.is_file()}
        for name in (SETUP, PORTABLE, FEED):
            if name not in names:
                self.problems.append(f"{name} is missing")
        assets = self.feed_assets() if FEED in names else []
        listed = {asset.get("FileName") for asset in assets}
        for name in sorted(names):
            if name.endswith(".nupkg") and name not in listed:
                self.problems.append(f"{name} isn't named in {FEED}, so no copy will ever download it")
        package = self.newest(assets)
        for asset in assets:
            self.check_asset(asset)
        if package and (self.folder / package).is_file():
            self.check_package(self.folder / package, names)
        return not self.problems

    def feed_assets(self):
        try:
            assets = json.loads((self.folder / FEED).read_text(encoding="utf-8-sig"))["Assets"]
        except (ValueError, KeyError, TypeError) as error:
            self.problems.append(f"{FEED} can't be read: {error!r}")
            return []
        if not assets:
            self.problems.append(f"{FEED} names no package")
        return assets

    def newest(self, assets):
        full = [asset for asset in assets if asset.get("Type") == "Full"]
        for asset in full:
            if version_number(asset.get("Version")) is None:
                self.problems.append(f"{FEED} names {asset.get('Version')}, a test version")
        numbered = [asset for asset in full if version_number(asset.get("Version"))]
        if not numbered:
            return full[-1].get("FileName") if full else None
        newest = max(numbered, key=lambda asset: version_number(asset["Version"]))
        if newest["Version"] != self.version:
            self.problems.append(f"the newest Windows version is {newest['Version']}, not {self.version}; a release that carries "
                                 "the last Windows version again is checked with that version")
        return newest.get("FileName")

    def check_asset(self, asset):
        name = asset.get("FileName") or "?"
        if asset.get("PackageId") != PACKAGE_ID:
            self.problems.append(f"{name} is a package of {asset.get('PackageId')}, not {PACKAGE_ID}")
        path = self.folder / name
        if not path.is_file():
            self.problems.append(f"{FEED} names {name}, which is missing")
            return
        if path.stat().st_size != asset.get("Size"):
            self.problems.append(f"{name} has {path.stat().st_size} bytes, {FEED} says {asset.get('Size')}")
        digest = hashlib.sha256()
        with path.open("rb") as file:
            for part in iter(lambda: file.read(1 << 20), b""):
                digest.update(part)
        if digest.hexdigest().upper() != str(asset.get("SHA256")).upper():
            self.problems.append(f"{name} has another SHA-256 than {FEED} says")

    def check_package(self, path, names):
        try:
            with zipfile.ZipFile(path) as package:
                inside = files_under(package, "lib/app/")
                self.check_app(package, inside)
                if PORTABLE in names:
                    self.check_portable(inside)
        except zipfile.BadZipFile as error:
            self.problems.append(f"{path.name} or {PORTABLE} can't be opened: {error}")
            return
        if SETUP in names:
            self.check_setup(path)

    def check_app(self, package, inside):
        for name in PROGRAMS:
            if name not in inside:
                self.problems.append(f"the package has no {name}")

        def text(name):
            return package.read(inside[name]).decode("utf-8-sig").strip() if name in inside else ""

        feed, own = text("YardletUpdateFeed"), self.repository
        if feed != own:
            self.problems.append(f"the app looks for updates at {feed!r}, not at {own}" if feed else "the app has no update feed")
        if not text("YardletRelayURL").startswith("https://"):
            self.problems.append("the app has no relay, or one without https")
        try:
            ids = json.loads(text("YardletSignIns.json") or "{}")
        except ValueError:
            ids = {}
        missing = [name for name in SIGN_INS if not ids.get(f"Yardlet{name}OAuthClientID")]
        if missing:
            self.problems.append(f"the app has no sign-in for {' and '.join(missing)}")
        self.built_from = text("commit.txt")
        if not self.built_from:
            self.problems.append("the app doesn't say which commit it was built from: it wasn't packed with pack.ps1 -Release")
        elif self.commit and self.built_from != self.commit:
            self.warnings.append(f"the app was built from {self.built_from}, the release's tag names {self.commit}: the notes should say so")
        if APP in inside and not is_signed(package.read(inside[APP])):
            self.warnings.append(f"{APP} isn't signed")

    def check_portable(self, inside):
        with zipfile.ZipFile(self.folder / PORTABLE) as portable:
            app, top = files_under(portable, "current/"), files_under(portable, "")
        for name in ONLY_IN_ZIP:
            if name not in top:
                self.problems.append(f"{PORTABLE} has no {name}")
        wanted = {name: entry.CRC for name, entry in inside.items() if not ONLY_IN_PACKAGE.fullmatch(name)}
        found = {name: entry.CRC for name, entry in app.items()}
        different = sorted(name for name in wanted.keys() | found.keys() if wanted.get(name) != found.get(name))
        if different:
            self.problems.append(f"{PORTABLE} holds another build than the package: {len(different)} files differ, "
                                 f"such as {different[0]}")

    def check_setup(self, package):
        with (self.folder / SETUP).open("rb") as setup, package.open("rb") as file:
            with mmap.mmap(setup.fileno(), 0, access=mmap.ACCESS_READ) as whole:
                place = whole.find(file.read(4096))
                file.seek(0)
                holds = place >= 0
                while holds and (part := file.read(1 << 20)):
                    holds = whole[place:place + len(part)] == part
                    place += len(part)
                if not holds:
                    self.problems.append(f"{SETUP} doesn't hold {package.name}: it installs another build")
                if not is_signed(whole):
                    self.warnings.append(f"{SETUP} isn't signed, so Windows warns everyone who opens it")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("folder")
    parser.add_argument("--version", required=True)
    parser.add_argument("--commit")
    parser.add_argument("--repository", default="https://github.com/zzunkie/yardlet")
    options = parser.parse_args()
    check = Check(options.folder, options.version.removeprefix("v"), options.repository, options.commit)
    passed = check.run()
    on_github = bool(os.environ.get("GITHUB_ACTIONS"))
    for kind, lines in (("warning", check.warnings), ("error", check.problems)):
        for line in lines:
            print(f"::{kind}::{line}" if on_github else f"{kind}: {line}")
    if passed:
        print(f"The Windows files of {check.version} belong together, built from {check.built_from}")
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
