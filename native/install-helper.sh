#!/bin/bash
set -euo pipefail
out="$1/Contents/Library"
name=com.irspeedy.client.mac.tunnel
mkdir -p "$out/LaunchDaemons" "$out/LaunchServices"
cp "native/$name.plist" "$out/LaunchDaemons/"
plutil -lint "$out/LaunchDaemons/$name.plist"
for arch in arm64 x86_64; do
  xcrun clang -target "$arch-apple-macosx13.0" -O2 -fobjc-arc -DIRSPEEDY_DAEMON \
    -c core/proxy.m -o "build/preferences-$arch.o"
  xcrun clang -target "$arch-apple-macosx13.0" -O2 -fobjc-arc \
    -c native/ProxyOwner.m -o "build/owner-$arch.o"
  xcrun swiftc -O -swift-version 5 -target "$arch-apple-macosx13.0" \
    -import-objc-header native/ProxyLease.h -framework Foundation -framework SystemConfiguration -framework Security \
    "build/preferences-$arch.o" "build/owner-$arch.o" native/Peer.swift native/Daemon.swift -o "build/daemon-$arch"
  xcrun swiftc -O -swift-version 5 -target "$arch-apple-macosx13.0" \
    native/Peer.swift native/UpdateKit.swift native/UpdateAgent.swift -o "build/update-$arch"
done
agent="$1/Contents/Helpers/UpdateAgent"
xcrun lipo -create build/update-arm64 build/update-x86_64 -output "$agent"
chmod 755 "$agent"
codesign --force --sign - "$agent"
"$agent" --self-test
xcrun lipo -create build/daemon-arm64 build/daemon-x86_64 -output "$out/LaunchServices/$name"
chmod 755 "$out/LaunchServices/$name"
xcrun lipo -info "$out/LaunchServices/$name"
