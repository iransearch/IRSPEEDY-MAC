#!/bin/bash
# Exercise both distribution paths after the signing keychain has been removed.
set -euo pipefail
cd "$(dirname "$0")/.."
prefix="IRSPEEDY-${APP_VERSION:?}-universal"
dmg="$PWD/dist/$prefix.dmg"
archive="$PWD/dist/$prefix.zip"
work=$(mktemp -d)
mount="$work/mount"
mounted=no
cleanup() {
    if [[ "$mounted" == yes ]]; then
        hdiutil detach "$mount" >/dev/null || return 1
    fi
    rm -rf "$work"
}
trap cleanup EXIT
mkdir "$mount" "$work/from-dmg" "$work/from-zip"
(cd dist && shasum -a 256 -c SHA256SUMS)
bash ci/check_origin.sh "$dmg"
bash ci/check_origin.sh "$archive"
hdiutil attach "$dmg" -readonly -nobrowse -mountpoint "$mount"
mounted=yes
grep -Fq "releases/download/v$APP_VERSION/$prefix.zip" "$mount/INSTALL-fa.txt"
ditto "$mount/IRSPEEDY.app" "$work/from-dmg/IRSPEEDY.app"
hdiutil detach "$mount"
mounted=no
ditto -x -k "$archive" "$work/from-zip"
for format in dmg zip; do
    app="$work/from-$format/IRSPEEDY.app"
    bash ci/check_origin.sh "$app"
    bash ci/inspect.sh "$app"
    codesign --verify --deep --strict --all-architectures "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute --verbose=4 "$app"
    syspolicy_check distribution "$app"
    "$app/Contents/Helpers/UpdateAgent" --verify-release "$dmg" "$app" "$APP_VERSION" "$BUILD_NUMBER"
    echo "Verified standalone installation from $format"
done
diff -qr "$work/from-dmg/IRSPEEDY.app" "$work/from-zip/IRSPEEDY.app"
# Run only on a disposable GitHub runner. Use a user-scoped read-only Mach
# service to test the signed app and daemon together without admin privileges.
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    bash ci/verify_service.sh "$work/from-dmg/IRSPEEDY.app"
fi
