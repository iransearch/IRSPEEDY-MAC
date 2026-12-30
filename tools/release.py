"""Prepare the next version, test and push one reviewed change set on main."""
import argparse
from pathlib import Path
import re
import subprocess as sp
import sys

def run(*args, capture=False):
    return sp.run(args, check=True, stdout=sp.PIPE if capture else None,
                  text=True).stdout

def bump(source):
    def next_version(match):
        major, minor, patch, build = match.groups()
        return f"version: {major}.{minor}.{int(patch)+1}+{int(build)+1}"
    result, count = re.subn(r"^version: (\d+)\.(\d+)\.(\d+)\+(\d+)$",
                            next_version, source, flags=re.MULTILINE)
    if count != 1:
        raise ValueError("Invalid pubspec version")
    return result

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("message")
    args = parser.parse_args()
    if run("git", "branch", "--show-current", capture=True).strip() != "main":
        sys.exit("Use the macOS main branch.")
    run("git", "fetch", "origin", "main")
    if run("git", "rev-parse", "origin/main", capture=True) != run("git", "rev-parse", "HEAD", capture=True):
        sys.exit("Reconcile local work and origin/main before release.")
    if not run("git", "diff", "--cached", "--name-only", capture=True):
        sys.exit("Stage the intended changes before release.")
    run("git", "diff", "--exit-code", "--quiet")
    if run("git", "ls-files", "--others", "--exclude-standard", capture=True):
        sys.exit("Resolve untracked files before release.")
    path = Path("pubspec.yaml")
    original = path.read_text()
    if original == run("git", "show", "HEAD:pubspec.yaml", capture=True) or re.search(
            r"^version: (.+)$", original, re.M)[1] == re.search(
            r"^version: (.+)$", run("git", "show", "HEAD:pubspec.yaml", capture=True), re.M)[1]:
        path.write_text(bump(original))
    run(sys.executable, "tools/graph.py")
    run("git", "add", "pubspec.yaml", "docs/codegraph")
    run(sys.executable, "tools/graph.py", "--check")
    for folder in ("tools", "ci"):
        run(sys.executable, "-m", "unittest", "discover", "-s", folder)
    run("git", "diff", "--cached", "--check")
    version = re.search(r"^version: (.+)$", path.read_text(), re.M)[1]
    run("git", "commit", "-m", f"{args.message} ({version})")
    run("git", "push", "origin", "HEAD:main")
