# rtadvd that never blocks on send (macOS 26)

InternetSharing, which serves vmnet shared networks for VMs and containers, can hang forever. When it stops a network, it sends rtadvd SIGTERM and waits on its main queue until rtadvd exits. rtadvd sends a final router advertisement with a blocking `sendmsg()`, which can sleep in `sbwait` forever when a socket content filter (cfil, for example a VPN client's socket filter) keeps the send buffer full after a failed `sosend_reinject()`. From then on every `vmnet_network_create` blocks.

Workaround without the patch: `sudo kill -9 $(pgrep -P $(pgrep -x InternetSharing) -x rtadvd)`.

## Fix

rtadvd has one send call, `sendmsg()` in `ra_output()`, used for periodic, solicited and final RAs. With `MSG_DONTWAIT` the send fails with `EAGAIN` instead of blocking, rtadvd logs it and goes on, and during shutdown it exits. The source change is in `rtadvd.tproj/rtadvd.c` on this branch.

`SO_SNDTIMEO` would cover the same sends but needs a new `setsockopt` call; `O_NONBLOCK` would also make receives non-blocking.

## Binary patch

This branch is based on `network_cmds-606.140.1`, the last release with rtadvd source (2021). The rtadvd in macOS 26 is newer (DNR, PvD and captive-portal options, `userspace_ethernet` and `netsrc` control sockets), so building this source would lose features. `patch-binary.sh` instead patches Apple's own binary (x86_64 slice). It doesn't depend on fixed offsets:

1. It finds every `call _sendmsg` with `otool -tV` (in 26.7.3 there is one, in `ra_output`).
2. It writes a stub into the unused zero padding at the end of the `__TEXT` segment (mapped executable):
   ```
   or   edx, 0x80     ; flags |= MSG_DONTWAIT
   jmp  _sendmsg
   ```
3. It points each call at the stub, and ad-hoc signs the result with the original identifier and entitlements.

It stops if there is no `_sendmsg` call, no x86_64 slice, or no free padding. On macOS 26.7.3 (25G342) it changes the call at `0x100007260` to go through a stub at `0x10000aae0`.

## Install and revert

Needs SIP and authenticated-root disabled (`csrutil disable; csrutil authenticated-root disable` from Recovery). `install.sh` mounts the system volume, replaces `/usr/sbin/rtadvd` and blesses a new boot snapshot.

```
cd macos26
cp /usr/sbin/rtadvd rtadvd.apple-stock        # keep Apple's binary for reverting
bash patch-binary.sh                          # writes rtadvd.patched
sudo bash install.sh patched && sudo reboot
sudo bash install.sh stock && sudo reboot     # revert
```

A macOS update puts Apple's binary back; run `patch-binary.sh` and `install.sh` again.

## Why upstream has no such fix

FreeBSD and NetBSD rtadvd and OpenBSD's rad also call `sendmsg(…, 0)` on a blocking raw socket. On their kernels that can't hang: a raw ICMPv6 send never waits for send-buffer space, it either hands the packet to the interface or fails. macOS adds the content-filter layer, which holds outgoing data in the socket's send buffer until the filter rules on it, and keeps it there when reinjection fails. Only there can a raw-socket send block forever.

Details and captures: [apple/container#2051](https://github.com/apple/container/issues/2051#issuecomment-7680474293).
