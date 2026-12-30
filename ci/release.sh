#!/bin/bash
# Only run on a trusted macOS machine with a Developer ID Application identity.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${MACOS_CERTIFICATE_P12_BASE64:?Missing Developer ID Application P12}"
: "${MACOS_CERTIFICATE_PASSWORD:?Missing P12 password}"
: "${APPLE_TEAM_ID:?Missing Apple team}"
[[ "$APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || { echo "Invalid Apple team" >&2; exit 1; }
if [[ -n ${APPLE_API_KEY_P8_BASE64:-} ]]; then
    : "${APPLE_API_KEY_ID:?Missing key ID}" "${APPLE_API_ISSUER_ID:?Missing issuer ID}"
else
    : "${APPLE_ID:?Missing Apple ID or API key}" "${APPLE_APP_SPECIFIC_PASSWORD:?Missing app-specific password}"
fi

work=$(mktemp -d)
keychain="$work/signing.keychain-db"
mount="$work/mounted"
cleanup() {
    if [[ -d "$mount" ]]; then
        hdiutil detach "$mount" -force >/dev/null 2>&1 || true
    fi
    security delete-keychain "$keychain" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT
python3 ci/version.py > "$work/version"
cmp "$work/version" build/release-ready
source "$work/version"
export APP_VERSION BUILD_NUMBER
app=build/IRSPEEDY.app
contents="$app/Contents"
dmg="IRSPEEDY-$APP_VERSION-universal.dmg"
bash ci/inspect.sh "$app"
test -s build/ThroneCore-source.tar.gz

# Limit key access to codesign. No login keychain or global search list is replaced.
password=$(openssl rand -hex 32)
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 10800 "$keychain"
security unlock-keychain -p "$password" "$keychain"
printf %s "$MACOS_CERTIFICATE_P12_BASE64" | base64 -D > "$work/sign.p12"
security import "$work/sign.p12" -f pkcs12 -k "$keychain" -P "$MACOS_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
rm "$work/sign.p12"
unset MACOS_CERTIFICATE_P12_BASE64 MACOS_CERTIFICATE_PASSWORD
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
unset password
identity=$(security find-identity -v -p codesigning "$keychain" |
    awk -v team="($APPLE_TEAM_ID)" '/"Developer ID Application: / && index($0,team) {print $2}')
if ! [[ "$identity" =~ ^[A-Fa-f0-9]{40}$ ]]; then
    echo "Expected exactly one valid Developer ID Application identity for the configured team." >&2
    exit 1
fi

if [[ -n ${APPLE_API_KEY_P8_BASE64:-} ]]; then
    printf %s "$APPLE_API_KEY_P8_BASE64" | base64 -D > "$work/auth.p8"
    auth=(--key "$work/auth.p8" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER_ID")
else
    auth=(--apple-id "$APPLE_ID" --password "$APPLE_APP_SPECIFIC_PASSWORD" --team-id "$APPLE_TEAM_ID")
fi
unset APPLE_ID APPLE_APP_SPECIFIC_PASSWORD APPLE_API_KEY_P8_BASE64 APPLE_API_KEY_ID APPLE_API_ISSUER_ID

# Sign inner code first. Application entitlements must never be copied to the daemon.
sign() {
    codesign --force --keychain "$keychain" --sign "$identity" --timestamp --options runtime "$@"
}
while IFS= read -r -d '' node; do
    sign "$node"
done < <(find "$contents/Frameworks" -depth \( -type d -name '*.framework' -o -type f -name '*.dylib' \) -print0)
sign --identifier com.irspeedy.client.mac.core "$contents/Helpers/ThroneCore"
sign --identifier com.irspeedy.client.mac.proxy "$contents/Helpers/ProxyLease"
sign --identifier com.irspeedy.client.mac.tunnel "$contents/Library/LaunchServices/com.irspeedy.client.mac.tunnel"
sign "$app"
codesign --verify --deep --strict --all-architectures --verbose=2 "$app"

notarize() {
    local upload=$1 target=$2 reply="$work/notary.json" submission status
    xcrun notarytool submit "$upload" "${auth[@]}" --wait --timeout 40m --output-format json > "$reply"
    submission=$(plutil -extract id raw "$reply")
    status=$(plutil -extract status raw "$reply")
    echo "Apple submission $submission for $(basename "$target") returned $status"
    if [[ "$status" != Accepted ]]; then
        xcrun notarytool log "$submission" "${auth[@]}" || true
        exit 1
    fi
    for attempt in 1 2 3 4; do
        if xcrun stapler staple "$target"; then break; fi
        sleep 15
    done
    xcrun stapler validate "$target"
}

ditto -c -k --keepParent "$app" "$work/IRSPEEDY.zip"
notarize "$work/IRSPEEDY.zip" "$app"
mkdir "$work/stage"
ditto "$app" "$work/stage/IRSPEEDY.app"
ln -s /Applications "$work/stage/Applications"
hdiutil create -volname IRSPEEDY -srcfolder "$work/stage" -format UDZO -fs HFS+ "$work/$dmg"
codesign --keychain "$keychain" --sign "$identity" --timestamp --identifier com.irspeedy.client.mac.dmg "$work/$dmg"
notarize "$work/$dmg" "$work/$dmg"
codesign --verify --strict --verbose=2 "$work/$dmg"
spctl --assess --type open --context context:primary-signature --verbose=4 "$work/$dmg"
mkdir "$mount"
hdiutil attach "$work/$dmg" -readonly -nobrowse -mountpoint "$mount"
installed="$mount/IRSPEEDY.app"
bash ci/inspect.sh "$installed"
codesign --verify --deep --strict --all-architectures --verbose=2 "$installed"
xcrun stapler validate "$installed"
spctl --assess --type execute --verbose=4 "$installed"
syspolicy_check distribution "$installed"
hdiutil detach "$mount"
mkdir -p dist
cp "$work/$dmg" build/ThroneCore-source.tar.gz dist/
(cd dist && shasum -a 256 "$dmg" ThroneCore-source.tar.gz > SHA256SUMS)
