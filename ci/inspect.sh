#!/bin/bash
# Run before signing and again against the read-only, mounted distribution.
set -euo pipefail
contents="${1:?Missing app}/Contents"
plist="$contents/Info.plist"
check() {
    local actual
    actual=$(plutil -extract "$1" raw "$plist")
    if [[ "$actual" != "$2" ]]; then
        echo "Expected $1 to be $2, got $actual" >&2
        exit 1
    fi
}
check CFBundleIdentifier com.irspeedy.client.mac
check CFBundleShortVersionString "${APP_VERSION:?Missing release version}"
check CFBundleVersion "${BUILD_NUMBER:?Missing build number}"
check LSMinimumSystemVersion 13.0
for binary in MacOS/IRSPEEDY Helpers/ThroneCore Helpers/ProxyLease Library/LaunchServices/com.irspeedy.client.mac.tunnel \
              Frameworks/App.framework/App Frameworks/FlutterMacOS.framework/FlutterMacOS; do
    test -x "$contents/$binary"
    lipo "$contents/$binary" -verify_arch arm64 x86_64
done
plutil -lint "$contents"/Library/LaunchDaemons/*.plist
# Include plugin frameworks and dynamically loaded libraries, regardless of filename.
while IFS= read -r -d '' path; do
    if [[ $(file -b "$path") == *Mach-O* ]]; then
        echo "Verifying Intel and Apple Silicon in $path"
        lipo "$path" -verify_arch arm64 x86_64
    fi
done < <(find "$contents" -type f -print0)
