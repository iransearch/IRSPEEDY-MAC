#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
destination=${1:?Usage: bash core/build.sh <app/Contents/Helpers>}
mkdir -p "$destination" "$root/build"
destination=$(cd "$destination" && pwd)
resources="$destination/../Resources"
mkdir -p "$resources"
export MACOSX_DEPLOYMENT_TARGET=13.0
revision=b9d36f308872e0772bc337edc1c3743613ba856b
work=$(mktemp -d)
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
sourceDir="$work/ThroneCore-source"
mkdir -p "$sourceDir/core" "$sourceDir/upstream/core/internal"
if [[ -f "$root/upstream/core/go.mod" && -d "$root/download" ]]; then
    # Rebuild from the complete source asset shipped beside the DMG.
    cp -R "$root/upstream/." "$sourceDir/upstream/"
    export GOPROXY="file://$root/download"
else
    git clone --quiet --depth 1 --branch 1.5.0 https://github.com/throneproj/Throne.git "$work/Throne"
    test "$(git -C "$work/Throne" rev-parse HEAD)" = "$revision"
    cp "$work/Throne/LICENSE" "$sourceDir/upstream/"
    cp "$work/Throne/core/go.mod" "$work/Throne/core/go.sum" "$sourceDir/upstream/core/"
    cp -R "$work/Throne/core/internal/"{boxmain,distro,xray,xraydns,netmon} "$sourceDir/upstream/core/internal/"
fi
cp "$here/"*.go "$here/proxy.m" "$here/build.sh" "$here/NOTICE.txt" "$sourceDir/core/"
cp "$sourceDir/upstream/LICENSE" "$resources/Throne-GPL-3.txt"
cp "$here/NOTICE.txt" "$resources/Throne-NOTICE.txt"
cd "$sourceDir/upstream/core"
mkdir -p cmd/irspeedy
cp "$sourceDir/core/"*.go cmd/irspeedy/
export GOMODCACHE="$work/modcache" GOTOOLCHAIN=local GOWORK=off
export CGO_ENABLED=1 CGO_LDFLAGS="-weak_framework UniformTypeIdentifiers"
flags="-s -w -checklinkname=0 -X runtime.godebugDefault=multipathtcp=0,tlsdemote256ecc=0,x509sslcertoverrideplatform=0"
tags=with_clash_api,with_quic,with_wireguard,with_utls,with_gvisor,badlinkname,tfogo_checklinkname0
go test -mod=readonly -tags "$tags" -ldflags "$flags" ./cmd/irspeedy
for goarch in amd64 arm64; do
    arch=$goarch
    if [[ "$arch" = amd64 ]]; then arch=x86_64; fi
    GOOS=darwin GOARCH=$goarch CC="clang -arch $arch" CXX="clang++ -arch $arch" \
        go build -mod=readonly -trimpath -buildvcs=false -ldflags "$flags" -tags "$tags" \
        -o "$work/core-$arch" ./cmd/irspeedy
done
lipo -create "$work/core-x86_64" "$work/core-arm64" -output "$destination/ThroneCore"
chmod 755 "$destination/ThroneCore"
xcrun clang -arch arm64 -arch x86_64 -fobjc-arc -framework Foundation -framework Security \
    -framework SystemConfiguration "$here/proxy.m" -o "$destination/ProxyLease"
for helper in ThroneCore ProxyLease; do
    lipo "$destination/$helper" -verify_arch arm64 x86_64
    codesign --force --sign - "$destination/$helper"
done
"$destination/ProxyLease" --self-test
# Isolated cache contains only this build's dependencies. Preserve exact
# module zips, licenses and metadata as a local Go proxy for offline rebuilds.
cp -R "$GOMODCACHE/cache/download" "$sourceDir/"
rm -rf "$sourceDir/download/sumdb"
find "$sourceDir/download" -name '*.lock' -delete
COPYFILE_DISABLE=1 tar -czf "$root/build/ThroneCore-source.tar.gz" -C "$work" ThroneCore-source
