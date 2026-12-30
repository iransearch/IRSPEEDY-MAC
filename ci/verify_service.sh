#!/bin/bash
# This temporary LaunchAgent cannot register or approve the real LaunchDaemon.
set -euo pipefail
app="${1:?missing signed app}"
name=com.irspeedy.client.mac.verify-service
domain="gui/$(id -u)"
test "$(id -u)" != 0
test "$(stat -f %u /dev/console)" = "$(id -u)"
test "${RUNNER_ENVIRONMENT:-}" = github-hosted
work="$(mktemp -d)"
loaded=no
cleanup() {
    if [[ "$loaded" == yes ]]; then launchctl bootout "$domain/$name"; fi
    rm -rf "$work"
}
trap cleanup EXIT
python3 - "$app" "$work/$name.plist" "$name" <<'PY'
import plistlib,sys
from pathlib import Path
app, output, label = sys.argv[1:]
service = Path(app)/"Contents/Library/LaunchServices/com.irspeedy.client.mac.tunnel"
assert service.is_absolute() and service.is_file()
Path(output).write_bytes(plistlib.dumps(dict(Label=label, MachServices={label:True},
    ProgramArguments=[str(service),"--verify-service"], ProcessType="Interactive")))
PY
launchctl bootstrap "$domain" "$work/$name.plist"
loaded=yes
launchctl print "$domain/$name" >/dev/null
for attempt in 1 2; do
    python3 - "$app/Contents/MacOS/IRSPEEDY" <<'PY'
import subprocess,sys
subprocess.run([sys.argv[1],"--verify-service"], timeout=35, check=True)
PY
    echo "Signed app and service XPC round trip passed ($attempt)"
done
