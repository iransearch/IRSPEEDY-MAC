#!/bin/bash
set -euo pipefail
umask 077
cd "$GITHUB_WORKSPACE"
test -n "$IRSPEEDY_UI_USERNAME" && test -n "$IRSPEEDY_UI_PASSWORD" || { echo "Test account not configured"; exit 1; }
d="$CHECK_ROOT"
test -d "$d"
trap 'rm -f "$d/credentials"' EXIT
python3 - <<'PY'
from pathlib import Path
import json,os
with (Path(os.environ['CHECK_ROOT'])/'credentials').open("x") as f:
    json.dump([os.environ['IRSPEEDY_UI_USERNAME'].strip(),os.environ['IRSPEEDY_UI_PASSWORD']],f)
PY
unset IRSPEEDY_UI_USERNAME IRSPEEDY_UI_PASSWORD
touch "$d/result"
python3 signed-check/observe.py > "$d/monitor" 2>/dev/null &
observer=$!
for i in {1..25}; do if [[ -f "$d/ready" ]]; then break; fi; sleep .2; done
test -f "$d/ready" || { echo "No clean baseline"; exit 1; }
pgrep -x IRSPEEDY >/dev/null || { echo "First launch ended"; exit 1; }
ret=0
python3 - <<'PY' || ret=$?
from pathlib import Path
import re, os, subprocess, time
directory=Path(os.environ['CHECK_ROOT'])
end=time.monotonic()+410
with (directory/'result').open() as progress, (directory/'test.log').open('wb') as log:
    with subprocess.Popen([os.environ['RUNNER_TEMP']+'/desktop-test'],stdout=log,stderr=subprocess.STDOUT) as proc:
        while proc.poll() is None:
            for entry in progress:
                if re.fullmatch('UI [a-z-]{1,60}',entry.strip()):
                    print(entry.strip(),flush=True)
            if time.monotonic()>end:
                proc.terminate()
                try: proc.wait(3)
                except subprocess.TimeoutExpired: proc.kill()
                raise SystemExit(124)
            time.sleep(1)
        raise SystemExit(proc.returncode)

PY
if [[ -f "$d/credentials" ]]; then echo "No credentials consumed"; fi
rm -f "$d/credentials"
echo "UI runner exit: $ret"
grep -E '^UI [a-z-]+$' "$d/result" || true
grep -E '^SignedCheckpoint [a-z-]+$' "$d/test.log" || true
# Return the disposable runner to the original network state.
if pgrep -x IRSPEEDY >/dev/null; then
  "$RUNNER_TEMP/finish"
  sleep 3
fi
python3 - <<'PY'
import os,subprocess
try:
    if subprocess.run([os.environ['APP_PATH']+'/Contents/Helpers/ProxyLease','--recover'], timeout=14, capture_output=True).returncode:
        print("Lease recovery unconfirmed")
except subprocess.TimeoutExpired:
    print("Lease recovery unconfirmed")
PY
touch "$d/finished"
wait "$observer" || echo "Observer not complete"
grep -E '^(tunnel|proxy|repeat|login) [0-9.]+ [a-z0-9-]+$|^Network (restored|restoration unverified)$' "$d/monitor" || true
test -f "$d/restored" || exit 1

if [[ "$ret" != 0 || ! -e "$d/ready-for-input" ]]; then exit 1; fi

for m in proxy repeat tunnel; do
  test -s "$d/$m.png" && test -f "$d/$m.network" && test -f "$d/$m.http" || { echo "No verified connection for $m"; exit 1; }
done
