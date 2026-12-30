import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from version import parse, validate


class ReleaseTests(unittest.TestCase):
    def test_tunnel_service_matches_packaged_daemon(self):
        root = Path(__file__).resolve().parents[1]
        native = root / "native"
        label = "com.irspeedy.client.mac.tunnel"
        plist = plistlib.loads((native / (label + ".plist")).read_bytes())
        self.assertEqual(plist["Label"], label)
        self.assertEqual(plist["AssociatedBundleIdentifiers"], ["com.irspeedy.client.mac"])
        self.assertIs(plist["RunAtLoad"], True)
        self.assertNotIn("Program", plist)
        self.assertNotIn("KeepAlive", plist)
        self.assertEqual(plist["MachServices"], {label: True})
        self.assertEqual(plist["BundleProgram"], "Contents/Library/LaunchServices/" + label)
        self.assertIn(f'let tunnelLabel = "{label}"', (native / "Peer.swift").read_text())
        self.assertIn(plist["BundleProgram"].removeprefix("Contents/"), (root / "ci/inspect.sh").read_text())

    def test_initial_release_and_numeric_order(self):
        validate(parse("name: mac\nversion: 1.0.0+1\n"), None, [])
        validate(("1.0.10", "10"), "version: 1.0.9+9", ["v1.0.9", "other"])

    def test_reject_reuse_and_downgrade(self):
        for release in [("1.0.0", "11"), ("1.0.1", "10"), ("0.0.9", "12")]:
            with self.subTest(release=release), self.assertRaises(ValueError):
                validate(release, "version: 1.0.0+10", [])
        with self.assertRaises(ValueError):
            validate(("1.1.0", "11"), None, ["v1.1.0"])

    def test_invalid_version_not_passed_to_shell(self):
        for version in ["1.0.0", "1.0.0+0", "1.0.0+1; exit", "1.0.0+1\nversion: 1.0.0+2"]:
            with self.subTest(version=version), self.assertRaises(ValueError):
                parse("version: " + version)

    def test_signing_requires_credentials(self):
        result = subprocess.run(
            ["bash", "ci/release.sh"], cwd=Path(__file__).resolve().parents[1],
            env={"PATH": os.environ["PATH"]}, text=True, capture_output=True,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Missing Developer ID", result.stderr)

    def test_api_config_rejected_without_logging_values(self):
        private = "invalid-short-key"
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "ci").mkdir()
            for name in ("build.sh", "version.py"):
                shutil.copy(Path(__file__).with_name(name), root / "ci")
            (root / "pubspec.yaml").write_text("version: 1.0.0+1\n")
            config = '{"IRSPEEDY_REQUEST_ID":"demo","IRSPEEDY_SERVER_KEY":"' + private + '"}'
            result = subprocess.run(
                ["bash", "ci/build.sh"], cwd=root,
                env={"PATH": os.environ["PATH"], "IRSPEEDY_API_CONFIG": config},
                text=True, capture_output=True,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("24 ASCII", result.stderr)
            self.assertNotIn(private, result.stdout + result.stderr)

    def test_identity_visible_to_codesign_and_search_list_restored(self):
        script = (Path(__file__).parent / "release.sh").read_text()
        self.assertIn('security list-keychains -d user -s "$keychain"', script)
        self.assertIn('security list-keychains -d user -s "${previous[@]}"', script)
        self.assertLess(script.index('security find-identity -v -p codesigning |'),
                        script.index('codesign --force --sign "$identity"'))
        self.assertNotIn('codesign --keychain', script)


if __name__ == "__main__":
    unittest.main()
