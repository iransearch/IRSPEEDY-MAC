#!/bin/bash
set -euo pipefail
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$(uname -m)" = x86_64
test "$(id -u)" != 0
sw_vers -productVersion
work="$RUNNER_TEMP/signed-127"
mkdir -m 700 "$work"
app="$work/IRSPEEDY.app"
im="$work/release.dmg"
mount="$work/mount"
mkdir "$mount"
curl --fail --silent --show-error --retry 2 --max-time 150 --proto '=https' --proto-redir '=https' -L 'https://github.com/iransearch/IRSPEEDY-MAC/releases/download/v1.2.7/IRSPEEDY-1.2.7-universal.dmg' -o "$im"
echo "c1c9f02fb657da68d57a7fb06f7e5b13932a09d4cbfa116a681b8117eecb7cda  $im" | shasum -a 256 -c -
codesign --verify --strict "$im"
xcrun stapler validate "$im"
spctl --assess --type open --context context:primary-signature --verbose=2 "$im"
hdiutil attach "$im" -readonly -nobrowse -mountpoint "$mount" >/dev/null
trap 'hdiutil detach "$mount" >/dev/null' EXIT
ditto "$mount/IRSPEEDY.app" "$app"
codesign --verify --deep --strict --all-architectures "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = 1.2.7
helper="$app/Contents/Library/LaunchServices/com.irspeedy.client.mac.tunnel"
"$helper" --verify-core
echo "Signed helper private copy and self-test passed"
# Resolve the release helper's signing information from disk. This standalone
# test never represents itself as a signed peer and never registers or calls XPC.
python3 - "$work" "$helper" <<'PY'
import os,sys,json
from pathlib import Path
work,helper=sys.argv[1:]
peer=Path('native/Peer.swift').read_text()
a=peer.index('    var code: SecCode?')
b=peer.index('          SecCodeCopySigningInformation(', a)
lookup="""    let file = URL(fileURLWithPath: %s)
    var info: CFDictionary?
    var snapshot: SecStaticCode?
    guard SecStaticCodeCreateWithPath(file as CFURL, [], &snapshot) == errSecSuccess, let binary = snapshot,
""" % json.dumps(helper)
daemon=Path('native/Daemon.swift').read_text()
files=daemon[:daemon.index("@main\n")]
Path(work,'main.swift').write_text(peer[:a]+lookup+peer[b:]+'\n'+files+'\n'+Path('signed127-check/drive.swift').read_text())
PY
xcrun clang -target x86_64-apple-macosx13.0 -O2 -fobjc-arc -DIRSPEEDY_DAEMON \
    -c core/proxy.m -o "$work/preferences.o"
xcrun clang -target x86_64-apple-macosx13.0 -O2 -fobjc-arc \
    -c native/ProxyOwner.m -o "$work/owner.o"
xcrun swiftc -O -swift-version 5 -target x86_64-apple-macosx13.0 \
    -import-objc-header native/ProxyLease.h -framework Foundation -framework SystemConfiguration -framework Security \
    "$work/preferences.o" "$work/owner.o" "$work/main.swift" -o "$work/check"
