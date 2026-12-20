#!/bin/bash
# Put a rtadvd binary on the system volume and bless a new boot snapshot.
# Needs SIP and authenticated-root disabled. Run as root, then reboot.
#   sudo bash install.sh patched   # rtadvd.patched (MSG_DONTWAIT)
#   sudo bash install.sh stock     # rtadvd.apple-stock (revert)
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
case ${1:-} in
patched) SRC=$HERE/rtadvd.patched ;;
stock) SRC=$HERE/rtadvd.apple-stock ;;
*) echo "usage: $0 patched|stock" >&2; exit 2 ;;
esac
csrutil authenticated-root status | grep -q disabled || { echo "authenticated-root is enabled" >&2; exit 1; }
SNAP=$(mount | awk '$3 == "/" {print $1}')   # e.g. /dev/disk1s4s1
DEV=${SNAP%s[0-9]*}                          # the volume: /dev/disk1s4
MNT=/private/tmp/sysrw
mkdir -p "$MNT"
mount | grep -q " on $MNT " || mount -o nobrowse -t apfs "$DEV" "$MNT"
install -o root -g wheel -m 755 "$SRC" "$MNT/usr/sbin/rtadvd"
shasum -a 256 "$SRC" "$MNT/usr/sbin/rtadvd"
bless --folder "$MNT/System/Library/CoreServices" --bootefi --create-snapshot
umount "$MNT"
echo "Installed $(basename "$SRC"). Reboot to use it."
