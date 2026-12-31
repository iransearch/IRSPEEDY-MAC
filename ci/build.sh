#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
rm -f build/release-ready
python3 ci/version.py > "$work/version"
# Only numeric fields validated by version.py are emitted.
source "$work/version"
export APP_VERSION BUILD_NUMBER

python3 - "$work/config.json" <<'PY'
import json
import os
import re
import sys
from pathlib import Path
from urllib.parse import urlsplit

raw = os.getenv("IRSPEEDY_API_CONFIG", "")
config = {}
if raw:
    try:
        config = json.loads(raw)
    except ValueError:
        sys.exit("Invalid IRSPEEDY_API_CONFIG JSON")
    if not isinstance(config, dict) or set(config) != {"IRSPEEDY_REQUEST_ID", "IRSPEEDY_SERVER_KEY"}:
        sys.exit("Expected IRSPEEDY_REQUEST_ID and IRSPEEDY_SERVER_KEY only")
    for value in config.values():
        if not isinstance(value, str) or not value.strip() or not value.isprintable() or not value.isascii():
            sys.exit("The client configuration requires two nonempty ASCII strings")
        if os.getenv("GITHUB_ACTIONS") == "true":
            print("::add-mask::" + value.replace("%", "%25"))
    if len(config["IRSPEEDY_SERVER_KEY"]) != 24:
        sys.exit("The Windows-compatible server key must consist of 24 ASCII characters")
config["APP_VERSION"] = os.environ["APP_VERSION"]
config["BUILD_NUMBER"] = os.environ["BUILD_NUMBER"]
dsn = os.getenv("IRSPEEDY_CRASHRELAY_DSN", "").strip()
if not dsn and os.getenv("GITHUB_ACTIONS") == "true":
    sys.exit("Missing IRSPEEDY_CRASHRELAY_DSN for macOS release")
if dsn:
    # Validate before compiling. Never print the URL, key, or parser errors.
    try:
        origin, key, secret = dsn.split("|")
        endpoint = urlsplit(origin)
        if not (origin.startswith("https://") and origin.isascii() and
                not re.search(r"[\s\\@?#\x00-\x1f\x7f]", origin) and
                endpoint.hostname and endpoint.path in ("", "/") and
                not endpoint.netloc.endswith(":") and endpoint.port != 0 and
                re.fullmatch(r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", key) and
                re.fullmatch(r"[a-f0-9]{64}", secret)):
            raise ValueError
    except ValueError:
        sys.exit("Invalid IRSPEEDY_CRASHRELAY_DSN, expected a macOS ingest DSN")
    if os.getenv("GITHUB_ACTIONS") == "true":
        for value in (key, secret):
            print("::add-mask::" + value)
    config["IRSPEEDY_CRASHRELAY_DSN"] = dsn
    print("CrashRelay ingest configured for macOS, automatic reporting enabled")
Path(sys.argv[1]).write_text(json.dumps(config))
PY
configured=no
if [[ -n "${IRSPEEDY_API_CONFIG:-}" ]]; then configured=yes; fi
unset IRSPEEDY_API_CONFIG IRSPEEDY_CRASHRELAY_DSN
flutter build macos --release --no-pub --dart-define-from-file="$work/config.json" \
    --build-name="$APP_VERSION" --build-number="$BUILD_NUMBER"
rm "$work/config.json"
app=build/IRSPEEDY.app
rm -rf "$app"
ditto "build/macos/Build/Products/Release/IRSPEEDY.app" "$app"
bash ci/inspect.sh "$app" --runner
echo "Building ThroneCore and ProxyLease"
mkdir -p "$app/Contents/Helpers"
bash core/build.sh "$app/Contents/Helpers"
bash native/install-helper.sh "$app"
cp branding/OFL.txt "$app/Contents/Resources/Vazirmatn-OFL.txt"
[[ -s build/ThroneCore-source.tar.gz ]] || { echo "::error::Throne source archive missing"; exit 1; }
bash ci/inspect.sh "$app"
echo "Checking local connectivity through the assembled core"
"$app/Contents/Helpers/ThroneCore" --self-test
if [[ "$configured" != yes ]]; then
    echo "Missing IRSPEEDY_API_CONFIG. Build checks completed. Signing and publication blocked." >&2
    exit 1
fi
cp "$work/version" build/release-ready
