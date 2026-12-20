# rtadvd that never blocks on send (macOS 26)

InternetSharing, which serves vmnet shared networks for VMs and containers, can hang forever. When it stops a network, it sends rtadvd SIGTERM and waits on its main queue until rtadvd exits. rtadvd sends a final router advertisement with a blocking `sendmsg()`, which can sleep in `sbwait` forever when a socket content filter (cfil, for example a VPN client's socket filter) keeps the send buffer full after a failed `sosend_reinject()`. From then on every `vmnet_network_create` blocks.

Workaround without the patch: `sudo kill -9 $(pgrep -P $(pgrep -x InternetSharing) -x rtadvd)`.

## Fix

rtadvd has one send call, `sendmsg()` in `ra_output()`, used for periodic, solicited and final RAs. With `MSG_DONTWAIT` the send fails with `EAGAIN` instead of blocking, rtadvd logs it and goes on, and during shutdown it exits. The source change is in `rtadvd.tproj/rtadvd.c` on this branch.

`SO_SNDTIMEO` would cover the same sends but needs a new `setsockopt` call; `O_NONBLOCK` would also make receives non-blocking.

## Binary patch

This branch is based on `network_cmds-606.140.1`, the last release with rtadvd source (2021). The rtadvd in macOS 26 is newer (DNR, PvD and captive-portal options, `userspace_ethernet` and `netsrc` control sockets), so building this source would lose features. `patch-binary.sh` instead patches Apple's own binary from macOS 26.7.3 (25G342); it refuses if the bytes at the patch site differ:

```
x86_64 slice, file offset 0x7250 (ra_output)
before: e87b94ffff    call  debuglog("send RA on %s, # of waitings = %d")
        8b3d75550000  mov   edi, [rip+0x5575]     ; sock
        4c89fe        mov   rsi, r15              ; &sndmhdr
        31d2          xor   edx, edx              ; flags = 0
after:  8b3d7a550000  mov   edi, [rip+0x557a]     ; sock (same address)
        4c89fe        mov   rsi, r15
        ba80000000    mov   edx, 0x80             ; flags = MSG_DONTWAIT
        6690          nop
```

The debug log line is dropped to make room. The result is ad-hoc signed with the original identifier and entitlements.

## Install and revert

Needs SIP and authenticated-root disabled (`csrutil disable; csrutil authenticated-root disable` from Recovery). `install.sh` mounts the system volume, replaces `/usr/sbin/rtadvd` and blesses a new boot snapshot.

```
cd macos26
cp /usr/sbin/rtadvd rtadvd.apple-stock        # keep Apple's binary for reverting
bash patch-binary.sh                          # writes rtadvd.patched
sudo bash install.sh patched && sudo reboot
sudo bash install.sh stock && sudo reboot     # revert
```

A macOS update puts Apple's binary back, and the offsets only fit 25G342.

## Why upstream has no such fix

FreeBSD and NetBSD rtadvd and OpenBSD's rad also call `sendmsg(…, 0)` on a blocking raw socket. On their kernels that can't hang: a raw ICMPv6 send never waits for send-buffer space, it either hands the packet to the interface or fails. macOS adds the content-filter layer, which holds outgoing data in the socket's send buffer until the filter rules on it, and keeps it there when reinjection fails. Only there can a raw-socket send block forever.

Details and captures: [apple/container#2051](https://github.com/apple/container/issues/2051#issuecomment-7680474293).
