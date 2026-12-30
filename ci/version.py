"""Read the macOS version from pubspec.yaml and reject reused releases."""

import os
import re
import subprocess
import sys
from pathlib import Path

SEMVER = r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)"


def parse(source):
    matches = re.findall(rf"^version:[ \t]+({SEMVER})\+([1-9][0-9]*)[ \t]*$", source, re.M)
    if len(matches) != 1:
        raise ValueError("Expected one version entry in the form X.Y.Z+N")
    return matches[0]


def numbers(version):
    return tuple(map(int, version.split(".")))


def validate(current, previous, tags):
    version, build = current
    if previous:
        older, older_build = parse(previous)
        if numbers(version) <= numbers(older) or int(build) <= int(older_build):
            raise ValueError("Increase both version and build number before pushing to main")
    for tag in tags:
        if re.fullmatch("v" + SEMVER, tag) and numbers(version) <= numbers(tag[1:]):
            raise ValueError(f"{version} must be newer than {tag}")


def git(*args):
    return subprocess.check_output(["git", *args], text=True)


if __name__ == "__main__":
    release = parse(Path("pubspec.yaml").read_text())
    if "--check" in sys.argv:
        before = os.environ.get("BEFORE")
        if not before or before == "0" * 40:
            history = git("rev-list", "--parents", "-1", "HEAD").split()
            before = history[1] if len(history) > 1 else None
        previous = None
        if before and git("ls-tree", "--name-only", before, "pubspec.yaml").strip():
            previous = git("show", f"{before}:pubspec.yaml")
        validate(release, previous, git("tag", "--list", "v*").splitlines())
    print(f"APP_VERSION={release[0]}\nBUILD_NUMBER={release[1]}")
