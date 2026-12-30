#!/bin/bash
set -euo pipefail
umask 077
sourceDir="$CHECK_ROOT"
pub="$PWD/signed-check/recipient.pem"
cd "$sourceDir"
files=()
for mode in tunnel proxy; do
  if [[ -f "$mode.png" && ! -L "$mode.png" && -f "$mode.ui" && -f "$mode.http" && -f "$mode.network" ]]; then
    if [[ "$mode" = tunnel ]]; then out="01-tunnel-connected.png"; else out="02-proxy-connected.png"; fi
    mv "$mode.png" "$out"
    files+=("$out")
  fi
done
if [[ ${#files[@]} == 0 ]]; then echo "No verified connected frame"; exit 0; fi
shasum -a 256 "${files[@]}" > SHA256SUMS
zip -q -X screens.zip SHA256SUMS "${files[@]}"
"$OPENSSL_BIN" cms -encrypt -binary -in screens.zip -outform DER -aes-256-gcm -recip "$pub" -keyopt rsa_padding_mode:oaep -keyopt rsa_oaep_md:sha256 -out "$RUNNER_TEMP/screens.cms"
echo "has_screens=true" >> "$GITHUB_OUTPUT"
