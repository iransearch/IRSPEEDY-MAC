#!/bin/bash
set -euo pipefail
umask 077
test "$(id -u)" != 0
test "$(stat -f %u /dev/console)" = "$(id -u)"
test -z "$(pgrep -x IRSPEEDY || true)"
app=/Applications/IRSPEEDY.app
if ! test -w /Applications; then mkdir -p "$HOME/Applications"; app="$HOME/Applications/IRSPEEDY.app"; fi
test ! -e "$app" && test ! -L "$app" || exit 1
im="$RUNNER_TEMP/IRSPEEDY-1.2.6-universal.dmg"
mount="$(mktemp -d)"
cd "$RUNNER_TEMP"
curl --fail --silent --show-error --retry 2 --max-time 150 --proto '=https' --proto-redir '=https' -L 'https://github.com/iransearch/IRSPEEDY-MAC/releases/download/v1.2.6/IRSPEEDY-1.2.6-universal.dmg' -o "$im"
echo "0feb89216c99d5591d068be8452bd1b8f987bdd85008de53068bc8c6bd8e35d1  $im" | shasum -a 256 -c -
codesign --verify --strict "$im"
xcrun stapler validate "$im"
spctl --assess --type open --context context:primary-signature --verbose=2 "$im"
hdiutil attach "$im" -readonly -nobrowse -mountpoint "$mount" >/dev/null
trap 'hdiutil detach "$mount" >/dev/null' EXIT
ditto "$mount/IRSPEEDY.app" "$app"
codesign --verify --deep --strict --all-architectures "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"
for pair in CFBundleIdentifier:com.irspeedy.client.mac CFBundleShortVersionString:1.2.6 CFBundleVersion:14; do
  test "$(plutil -extract "${pair%:*}" raw "$app/Contents/Info.plist")" = "${pair#*:}"
done
lipo "$app/Contents/MacOS/IRSPEEDY" -verify_arch x86_64 arm64
echo "Verified installed IRSPEEDY 1.2.6+14"
echo "APP_PATH=$app" >> "$GITHUB_ENV"
