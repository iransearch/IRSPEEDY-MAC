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
cp "$here/"*.go "$here/"*.go.in "$here/proxy.m" "$here/build.sh" "$here/adapt_pool.py" "$here/NOTICE.txt" "$sourceDir/core/"
cp "$sourceDir/upstream/LICENSE" "$resources/Throne-GPL-3.txt"
cp "$here/NOTICE.txt" "$resources/Throne-NOTICE.txt"
# Build-time, integrity-pinned data only. Keep the exact same inputs in the
# offline source release. The privileged helper never opens external rule files.
rules="$sourceDir/core/shield"
mkdir -p "$rules"
(
    cd "$rules"
    cat > SHA256SUMS <<'SUMS'
2b3d59abe81c38c823a434bab5a22142d38267b8af0390c9a8ece3fdd34bca99  geoip-malware.srs
5cc86ecbbc07562c7116fb3ac6aab95a1518fd879c8afed7729ce036c0c1cc21  geoip-phishing.srs
f04dba1ae69ee34d5d747f8647b5d6ba4ff19906465725fbda49ac02264d56a5  geosite-category-ads-all.srs
fae02a3b74e7e9b1f301acfb2eb5261fade21ed80657eddc60eae393eb5a21e9  geosite-category-cryptocurrency.srs
f16e6bb0d1ea75783f01117b332eabbd9e6e36e5c8c85e9fe675180f265ef5b8  geosite-category-porn.srs
0315e9e35221775c9baa4166d98f85bece28e31bad6c6901fc6fa6e092dbab8e  geosite-google@ads.srs
60184412747f356a0f629d3a5d58ce84be2b359b9c90fe81dc27f12485e4a2b6  geosite-malware.srs
fc486a554cb954e70f4262886993b75fa0c77ba856e1fc9f21fb094fb06c6227  geosite-nsfw.srs
8279995cc017eef0c4a8b669bd87e83c704759073ccb70fe8b6a69398e359fea  geosite-phishing.srs
513709b6090692937770df3509b8b61dc80e52c1721f1c2659c70eb129ab271c  geosite-social.srs
3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986  LICENSE
SUMS
    while read -r digest file; do
        if [[ -d "$here/shield" ]]; then
            cp "$here/shield/$file" "$file"
        else
            version=69fb3009bb4214d1a3e47248cfcc979c2ca21f1d
            if [[ "$file" = LICENSE ]]; then version=33fa2596e08bd20c47ecf276d21883cec36b1dfc; fi
            curl --fail --silent --show-error --retry 4 --max-time 45 --proto '=https' \
              "https://raw.githubusercontent.com/Chocolate4U/Iran-sing-box-rules/$version/$file" -o "$file"
        fi
    done < SHA256SUMS
    shasum -a 256 -c SHA256SUMS
)
cp "$rules/LICENSE" "$resources/IRSPEEDY-Shield-GPL-3.txt"
cd "$sourceDir/upstream/core"
mkdir -p cmd/irspeedy
cp "$sourceDir/core/"*.go cmd/irspeedy/
cp -R "$rules" cmd/irspeedy/shield
export GOMODCACHE="$work/modcache" GOTOOLCHAIN=local GOWORK=off
export CGO_ENABLED=1 CGO_LDFLAGS="-weak_framework UniformTypeIdentifiers"
flags="-s -w -checklinkname=0 -X runtime.godebugDefault=multipathtcp=0,tlsdemote256ecc=0,x509sslcertoverrideplatform=0"
tags=with_clash_api,with_quic,with_wireguard,with_utls,with_gvisor,badlinkname,tfogo_checklinkname0
# Use the same authenticated 204 criteria for background member ranking
# as for list probes. Keep the module cache and shipped upstream pristine.
module=github.com/sagernet/sing-box
sing=github.com/sagernet/sing
go mod download "$module" "$sing"
singDir=$(go list -mod=readonly -m -f '{{.Dir}}' "$sing")
test -f "$singDir/common/control/gateway_bsd.go"
cp -R "$singDir" "$work/sing"
chmod -R u+w "$work/sing"
boxDir=$(go list -mod=readonly -m -f '{{.Dir}}' "$module")
test -f "$boxDir/protocol/group/autoselector.go"
cp -R "$boxDir" "$work/sing-box"
chmod -R u+w "$work/sing-box"
python3 "$sourceDir/core/adapt_pool.py" "$work/sing-box" "$work/sing"
cp go.mod "$work/pool.mod"
cp go.sum "$work/pool.sum"
go mod edit -modfile="$work/pool.mod" -replace="$module=$work/sing-box" -replace="$sing=$work/sing"
go test -modfile="$work/pool.mod" -mod=readonly -tags "$tags" -ldflags "$flags" -run TestIRS "$module/protocol/group"
go test -modfile="$work/pool.mod" -mod=readonly -tags "$tags" -ldflags "$flags" ./cmd/irspeedy
for goarch in amd64 arm64; do
    arch=$goarch
    if [[ "$arch" = amd64 ]]; then arch=x86_64; fi
    GOOS=darwin GOARCH=$goarch CC="clang -arch $arch" CXX="clang++ -arch $arch" \
        go build -modfile="$work/pool.mod" -mod=readonly -trimpath -buildvcs=false -ldflags "$flags" -tags "$tags" \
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
