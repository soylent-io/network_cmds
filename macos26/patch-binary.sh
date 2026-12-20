#!/bin/bash
# Patch Apple's rtadvd (x86_64) so every sendmsg call passes MSG_DONTWAIT.
# Each `call _sendmsg` is redirected to a stub in unused __TEXT padding:
#   or edx, 0x80 ; jmp _sendmsg
# Finds the call sites and the padding itself, so it is not tied to one build.
# Usage: bash patch-binary.sh [rtadvd] [out]   (defaults: /usr/sbin/rtadvd, ./rtadvd.patched)
set -eu
IN=${1:-/usr/sbin/rtadvd}; OUT=${2:-rtadvd.patched}
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
if lipo -info "$IN" | grep -q '^Non-fat'; then cp "$IN" "$TMP/x86_64"; else lipo "$IN" -thin x86_64 -output "$TMP/x86_64"; fi
chmod u+w "$TMP/x86_64"
# Call sites of the _sendmsg stub: "<addr> callq <stub> ## symbol stub for: _sendmsg"
otool -tV "$TMP/x86_64" | awk '/call[q]?[ \t]+0x[0-9a-f]+[ \t]+## symbol stub for: _sendmsg$/ {print $1, $3}' > "$TMP/calls"
python3 - "$TMP/x86_64" "$TMP/calls" <<'EOF'
import struct, sys
path, calls = sys.argv[1], sys.argv[2]
b = bytearray(open(path, 'rb').read())
magic, cpu, _, _, ncmds, _, _, _ = struct.unpack_from('<8I', b, 0)
assert magic == 0xfeedfacf and cpu == 0x01000007, 'not an x86_64 Mach-O'

# __TEXT segment and its sections (LC_SEGMENT_64 = 0x19).
off, text, sects = 32, None, []
for _ in range(ncmds):
    cmd, size = struct.unpack_from('<2I', b, off)
    if cmd == 0x19 and b[off + 8:off + 24].rstrip(b'\0') == b'__TEXT':
        vmaddr, vmsize, fileoff, filesize = struct.unpack_from('<4Q', b, off + 24)
        nsects = struct.unpack_from('<I', b, off + 64)[0]
        text = (vmaddr, fileoff, filesize)
        for i in range(nsects):
            s = off + 72 + i * 80
            addr, ssize, soff = struct.unpack_from('<QQI', b, s + 32)
            sects.append((soff, soff + ssize))
    off += size
assert text, 'no __TEXT segment'
vmaddr, fileoff, filesize = text
va2off = lambda va: va - vmaddr + fileoff
off2va = lambda o: o - fileoff + vmaddr

sites = [tuple(int(x, 16) for x in l.split()) for l in open(calls) if l.strip()]
assert sites, 'no call to _sendmsg found'
stub = {s for _, s in sites}
assert len(stub) == 1, 'calls to more than one _sendmsg stub'
stub = stub.pop()

# Unused zero bytes in __TEXT after the last section (page padding).
need = 6 + 5  # or edx, imm32 ; jmp rel32
end_sect = max(e for _, e in sects)
cave = (end_sect + 15) & ~15
seg_end = fileoff + filesize
assert cave + need <= seg_end and not any(b[cave:cave + need]), 'no free padding in __TEXT'

cave_va = off2va(cave)
code = bytes.fromhex('81ca80000000')  # or edx, 0x80 (MSG_DONTWAIT)
code += b'\xe9' + struct.pack('<i', stub - (cave_va + len(code) + 5))  # jmp _sendmsg
b[cave:cave + need] = code
for site, _ in sites:
    o = va2off(site)
    assert b[o] == 0xe8, f'no call rel32 at {site:#x}'
    b[o + 1:o + 5] = struct.pack('<i', cave_va - (site + 5))
    print(f'call at {site:#x} -> {cave_va:#x}: or edx, 0x80; jmp {stub:#x} (_sendmsg)')
open(path, 'wb').write(b)
EOF
codesign -d --entitlements :- "$IN" > "$TMP/ent.plist" 2>/dev/null
id=$(codesign -dv "$IN" 2>&1 | sed -n 's/^Identifier=//p')
codesign -f -s - -i "${id:-com.apple.rtadvd}" --entitlements "$TMP/ent.plist" "$TMP/x86_64" 2>/dev/null
mv "$TMP/x86_64" "$OUT"
echo "wrote $OUT"
