#!/bin/bash
# Check the runner first, then the populated application and finally the signed image.
set -euo pipefail
contents="${1:?Missing app}/Contents"
plist="$contents/Info.plist"
fail() {
    echo "::error::$*" >&2
    exit 1
}
check() {
    local actual
    actual=$(plutil -extract "$1" raw "$plist") || fail "Missing $1 in $plist"
    echo "Bundle $1 = $actual"
    [[ "$actual" == "$2" ]] || fail "Expected $1 to be $2, got $actual"
}
universal() {
    local target=$1 slices
    [[ -s "$target" ]] || fail "Missing binary $target"
    slices=$(lipo -archs "$target") || fail "Unreadable binary $target"
    echo "Architectures of $target: $slices"
    lipo "$target" -verify_arch arm64 x86_64 || fail "Both Intel and Apple Silicon required in $target"
}
check CFBundleIdentifier com.irspeedy.client.mac
check CFBundleShortVersionString "${APP_VERSION:?Missing release version}"
check CFBundleVersion "${BUILD_NUMBER:?Missing build number}"
check LSMinimumSystemVersion 13.0
programs=(MacOS/IRSPEEDY)
if [[ "${2:-}" != --runner ]]; then
    programs+=(Helpers/ThroneCore Helpers/ProxyLease Helpers/UpdateAgent Library/LaunchServices/com.irspeedy.client.mac.tunnel)
    plutil -lint "$contents"/Library/LaunchDaemons/*.plist
fi
for binary in "${programs[@]}"; do
    [[ -x "$contents/$binary" ]] || fail "Missing executable permission on $binary"
    universal "$contents/$binary"
done
# A dynamically loaded framework may be read-only without executable file bits.
# Resolve the executable recorded by Xcode rather than assuming a template name.
for name in App FlutterMacOS; do
    framework="$contents/Frameworks/$name.framework"
    binary=$(plutil -extract CFBundleExecutable raw "$framework/Resources/Info.plist") ||
        fail "Missing $name framework executable declaration"
    [[ "$binary" != */* && -n "$binary" ]] || fail "Invalid framework executable for $name"
    universal "$framework/$binary"
done
while IFS= read -r -d '' path; do
    if [[ $(file -b "$path") == *Mach-O* ]]; then
        universal "$path"
    fi
done < <(find "$contents" -type f -print0)
