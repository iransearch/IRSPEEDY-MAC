#!/bin/bash
set -euo pipefail
umask 077
cd "$GITHUB_WORKSPACE"
test -n "$IRSPEEDY_UI_USERNAME" && test -n "$IRSPEEDY_UI_PASSWORD" || { echo "Test account not configured"; exit 1; }
d="$CHECK_ROOT"
test -d "$d/Build/Build/Products"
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
open -n "$APP_PATH"
sleep 6
ret=0
xcodebuild test-without-building -xctestrun "$d"/Build/Build/Products/*.xctestrun -destination 'platform=macOS,arch=x86_64' -parallel-testing-enabled NO -resultBundlePath "$d/Run.xcresult" > "$d/test.log" 2>&1 || ret=$?
if [[ -f "$d/credentials" ]]; then
  echo "No credentials consumed"
  grep -Ei 'xcodebuild: error:|test runner exited|failed to initialize|UI testing failure|Failed to launch|not authorized|UI testing requires|accessibility access|failed to load|request denied|test process exited' "$d/test.log" | cut -c1-240 | head -10 || true
fi
rm -f "$d/credentials"
echo "UI runner exit: $ret"
grep -E '^UI [a-z-]+$' "$d/result" || true
grep -E '^SignedCheckpoint [a-z-]+$' "$d/test.log" | sort -u || true
python3 - <<'PY'
import os,re
from pathlib import Path
d=Path(os.environ['CHECK_ROOT'])
data=(d/'test.log').read_text(errors='replace')
for k,p in {
 'authorization-required':r'not authorized|not permitted|[Aa]uthorization (?:failed|required)|enable UI testing|[Aa]ccessibility access|not trusted',
 'runner-start-failed':r'failed to launch|failed to start|could not launch|failed to initialize|early unexpected exit',
 'runner-configuration':r'could not be read|invalid test|no test|could not be found|not a valid|unknown option|missing required|does not exist',
 'accessibility-unavailable':r'AXError|AX error|kAXError|accessibility framework|failed to get snapshot',
 'ui-focus-unavailable':r'keyboard focus|not hittable|not interactable|failed to synthesize',
 'ui-screenshot-unavailable':r'cannot take screenshot|failed to take screenshot|screen recording|failed to capture|screenshot request failed',
 'ui-timeout':r'exceeded timeout|timed out|timeout waiting',
 'ui-tests-started':r'Test Case .*testInstalled.*started',
 'ui-tests-finished':r'Executed 1 test',
 'xcode-usage':r'Usage: xcodebuild|xcodebuild: error:'
}.items():
    if re.search(p,data,re.I):print('XCTest',k)
PY
# Return the disposable runner to the original network state.
if pgrep -x IRSPEEDY >/dev/null; then
  "$RUNNER_TEMP/finish"
  sleep 3
fi
"$APP_PATH/Contents/Helpers/ProxyLease" --recover || echo "Lease recovery unconfirmed"
touch "$d/finished"
wait "$observer" || echo "Observer not complete"
grep -E '^(tunnel|proxy|login) [0-9.]+ [a-z0-9-]+$|^Network (restored|restoration unverified)$' "$d/monitor" || true
test -f "$d/restored" || exit 1

if [[ "$ret" != 0 || ! -e "$d/ready-for-input" ]]; then exit 1; fi
