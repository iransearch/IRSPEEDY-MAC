"""Distribution must preserve signatures and reject pre-quarantined inputs."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class InstallTests(unittest.TestCase):
    def test_origin_check_is_read_only_and_fails_closed(self):
        with tempfile.TemporaryDirectory() as temp:
            fake = Path(temp, 'xattr')
            app = Path(temp, 'Test App.app')
            app.mkdir()
            fake.write_text(
                '#!/bin/sh\n'
                'test "$#" = 3 && test "$1" = -r && test "$2" = -s && test -d "$3" || exit 9\n'
                'printf "%s" "$LIST"\n'
                'exit "$RC"\n'
            )
            fake.chmod(0o700)
            for report, rc, success in [
                ('', 0, True),
                ('Test App.app: com.apple.FinderInfo', 0, True),
                ('Test App.app/Contents/MacOS/Test: com.apple.quarantine', 0, False),
                ('com.apple.quarantine', 0, False),
                ('', 2, False),
            ]:
                with self.subTest(report=report, rc=rc):
                    result = subprocess.run(
                        ['bash', 'ci/check_origin.sh', app], cwd=ROOT, capture_output=True,
                        env=dict(os.environ, PATH=temp + os.pathsep + os.environ['PATH'], LIST=report, RC=str(rc)))
                    self.assertEqual(result.returncode == 0, success)

    def test_only_stapled_archive_is_distributed(self):
        script = (ROOT / 'ci/release.sh').read_text()
        self.assertLess(script.index('notarize "$work/IRSPEEDY.zip" "$app"'),
                        script.index('ditto -c -k --sequesterRsrc --keepParent "$app" "$work/$archive"'))
        self.assertIn('shasum -a 256 "$dmg" "$archive" ThroneCore-source.tar.gz', script)
        workflow = (ROOT / '.github/workflows/macos-release.yml').read_text()
        self.assertLess(workflow.index('bash ci/verify_install.sh'), workflow.index('gh release create'))
        self.assertIn('.digest == $digest', workflow)
