#!/bin/bash
# Patch Apple's rtadvd (macOS 26.7.3, 25G342) so ra_output's sendmsg uses MSG_DONTWAIT.
# Usage: bash patch-binary.sh [rtadvd] [out]   (defaults: /usr/sbin/rtadvd, ./rtadvd.patched)
set -eu
IN=${1:-/usr/sbin/rtadvd}; OUT=${2:-rtadvd.patched}
STOCK_SHA=4da090f5ae0e45760591825bbb73d4c6ce7209d9bf0045dbc4cf4d2b726dfbc7
sha=$(shasum -a 256 "$IN" | cut -d' ' -f1)
[ "$sha" = "$STOCK_SHA" ] || { echo "$IN is not the 25G342 rtadvd (sha256 $sha)" >&2; exit 1; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
lipo "$IN" -thin x86_64 -output "$TMP/x86_64"
chmod u+w "$TMP/x86_64"
python3 - "$TMP/x86_64" <<'EOF'
import sys
p = sys.argv[1]; b = bytearray(open(p, 'rb').read()); off = 0x7250
old = bytes.fromhex('e87b94ffff' '8b3d75550000' '4c89fe' '31d2')  # debuglog; edi=sock; rsi=&msg; edx=0
new = bytes.fromhex('8b3d7a550000' '4c89fe' 'ba80000000' '6690')  # edi=sock; rsi=&msg; edx=MSG_DONTWAIT; nop
assert b[off:off + 16] == old, 'unexpected bytes at 0x7250'
b[off:off + 16] = new
open(p, 'wb').write(b)
EOF
codesign -d --entitlements :- "$IN" > "$TMP/ent.plist" 2>/dev/null
codesign -f -s - -i com.apple.rtadvd --entitlements "$TMP/ent.plist" "$TMP/x86_64"
mv "$TMP/x86_64" "$OUT"
echo "wrote $OUT"
otool -tV "$OUT" | grep -B3 '_sendmsg$'
