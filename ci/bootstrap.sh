#!/bin/bash
# Keep the generated runner out of source control and never overwrite a local runner.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -e macos ]]; then
    echo "The macos directory already exists. Move it aside before regenerating." >&2
    exit 1
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat native/TrafficHistory.swift ci/test_traffic_history.swift > "$work/usage-check.swift"
MACOSX_DEPLOYMENT_TARGET=13.0 xcrun swift "$work/usage-check.swift"
cat native/Peer.swift native/TunnelService.swift ci/test_tunnel_service.swift > "$work/service-check.swift"
MACOSX_DEPLOYMENT_TARGET=13.0 xcrun swift "$work/service-check.swift"
cat native/Peer.swift > "$work/proxy-check.swift"
sed -e '/^@main$/,$d' -e '/^private func consoleUser(/,/^}$/d' \
    -e 's/^private func privateCore()/private func signedPrivateCore()/' native/Daemon.swift >> "$work/proxy-check.swift"
cat ci/test_proxy_daemon.swift >> "$work/proxy-check.swift"
MACOSX_DEPLOYMENT_TARGET=13.0 xcrun swift -swift-version 5 "$work/proxy-check.swift"
xcrun clang -fobjc-arc -DIRS_PROXY_OWNER_TEST -framework Foundation -framework Security \
    native/ProxyOwner.m -o "$work/proxy-owner-check"
"$work/proxy-owner-check"
echo "Proxy lease cycles, rollback, owner and service checks passed"
flutter create --no-pub --platforms=macos --org=com.irspeedy --project-name=irspeedy_mac "$work/irspeedy_mac"
mac="$work/irspeedy_mac/macos"
runner="$mac/Runner"
cat > "$runner/Configs/AppInfo.xcconfig" <<'CONFIG'
ARCHS = arm64 x86_64
ONLY_ACTIVE_ARCH = NO
ENABLE_APP_SANDBOX = NO
PRODUCT_NAME = IRSPEEDY
PRODUCT_BUNDLE_IDENTIFIER = com.irspeedy.client.mac
PRODUCT_COPYRIGHT = Copyright © IRSPEEDY
CONFIG
sed -i '' -E 's/MACOSX_DEPLOYMENT_TARGET = [0-9.]+;/MACOSX_DEPLOYMENT_TARGET = 13.0;/g' \
    "$mac/Runner.xcodeproj/project.pbxproj"
# Developer ID builds use a local nonprivileged process and macOS proxy preferences.
# A sandboxed Runner cannot manage those preferences. Keep hardened runtime for release.
for entitlements in DebugProfile Release; do
    /usr/libexec/PlistBuddy -c "Delete :com.apple.security.app-sandbox" "$runner/$entitlements.entitlements"
done
/usr/libexec/PlistBuddy -c 'Add :NSLocalNetworkUsageDescription string برای اشتراک‌گذاری اتصال با دستگاه‌های شبکهٔ محلی در صورت انتخاب شما.' "$runner/Info.plist"
cp native/MainFlutterWindow.swift native/AppDelegate.swift "$runner/"
printf '\n' >> "$runner/MainFlutterWindow.swift"
cat native/Peer.swift >> "$runner/MainFlutterWindow.swift"
printf '\n' >> "$runner/MainFlutterWindow.swift"
cat native/Maintenance.swift >> "$runner/MainFlutterWindow.swift"
for source in native/UpdateKit.swift native/Desktop.swift native/TunnelService.swift native/TrafficHistory.swift native/TrafficDrawer.swift native/FloatingPanel.swift; do
    printf '\n' >> "$runner/MainFlutterWindow.swift"
    cat "$source" >> "$runner/MainFlutterWindow.swift"
done
xcrun swift ci/icon.swift branding/AppIcon.png "$work/square.png"
for px in 16 32 64 128 256 512 1024; do
    sips -z "$px" "$px" "$work/square.png" \
        --out "$runner/Assets.xcassets/AppIcon.appiconset/app_icon_$px.png" >/dev/null
done
mv "$mac" macos
