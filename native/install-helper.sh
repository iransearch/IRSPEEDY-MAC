#!/bin/bash
set -euo pipefail
out="$1/Contents/Library"
name=com.irspeedy.client.mac.tunnel
mkdir -p "$out/LaunchDaemons" "$out/LaunchServices"
cp "native/$name.plist" "$out/LaunchDaemons/"
plutil -lint "$out/LaunchDaemons/$name.plist"
for arch in arm64 x86_64; do
  xcrun swiftc -O -swift-version 5 -target "$arch-apple-macosx13.0" \
    native/Peer.swift native/Daemon.swift -o "build/daemon-$arch"
done
xcrun lipo -create build/daemon-arm64 build/daemon-x86_64 -output "$out/LaunchServices/$name"
chmod 755 "$out/LaunchServices/$name"
xcrun lipo -info "$out/LaunchServices/$name"
