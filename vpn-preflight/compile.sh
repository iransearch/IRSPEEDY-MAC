#!/bin/bash
set -euo pipefail
test "$RUNNER_ENVIRONMENT" = github-hosted
test "$(id -u)" != 0
root="$PWD"
cd "$RUNNER_TEMP"
archive=ThroneCore-source.tar.gz
curl -fsSL --retry 3 --max-time 180 --proto '=https' --proto-redir '=https' "https://github.com/iransearch/IRSPEEDY-MAC/releases/download/v1.2.6/$archive" -o "$archive"
echo "7d748880d2ce767a8d0b3f654096c76156d87ed720a03bf190db03866235c9d4  $archive" | shasum -a 256 -c -
tar -xzf "$archive"
src="$RUNNER_TEMP/ThroneCore-source"
export GOPROXY="file://$src/download" GOTOOLCHAIN=local GOWORK=off
export GOMODCACHE="$RUNNER_TEMP/modcache" MACOSX_DEPLOYMENT_TARGET=13.0
export CGO_ENABLED=1 CGO_LDFLAGS="-weak_framework UniformTypeIdentifiers"
cd "$src/upstream/core"
mkdir -p cmd/irspeedy
cp "$root/core/"*.go cmd/irspeedy/
cp -R "$src/core/shield" cmd/irspeedy/
flags="-s -w -checklinkname=0 -X runtime.godebugDefault=multipathtcp=0,tlsdemote256ecc=0,x509sslcertoverrideplatform=0"
tags=with_clash_api,with_quic,with_wireguard,with_utls,with_gvisor,badlinkname,tfogo_checklinkname0
module=github.com/sagernet/sing-box
go mod download "$module"
boxDir=$(go list -mod=readonly -m -f '{{.Dir}}' "$module")
cp -R "$boxDir" "$RUNNER_TEMP/sing-box"
chmod -R u+w "$RUNNER_TEMP/sing-box"
python3 "$root/core/adapt_pool.py" "$RUNNER_TEMP/sing-box"
go mod edit -replace="$module=$RUNNER_TEMP/sing-box"
go test -count=1 -mod=readonly -tags "$tags" -ldflags "$flags" ./cmd/irspeedy
# This test module is disposable. Only the test can narrow the device routes.
cp "$root/vpn-preflight/tun_test.go" cmd/irspeedy/preflight_darwin_test.go
python3 - <<'PY'
from pathlib import Path
src = Path("cmd/irspeedy/main.go")
text = src.read_text()
for old, new in [('func serve(', 'func preflightServe('),
                 ('engine, cancel, err := boxmain.Create(data,', 'engine, cancel, err := preflightCreate(data,')]:
    assert text.count(old) == 1, 'review the version under test'
    text = text.replace(old, new)
src.write_text(text)
PY
go test -c -mod=readonly -tags "$tags" -ldflags "$flags" -o "$RUNNER_TEMP/tunnel.test" ./cmd/irspeedy
