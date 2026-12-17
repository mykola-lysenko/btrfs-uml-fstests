#!/bin/bash
# run-qemu.sh — native rootless qemu wrapper (no docker). Args pass through.
# A system qemu wins when one is installed: the bundled binary looks for its
# modules in /usr/lib/x86_64-linux-gnu/qemu, and a system package of another
# build there makes it abort ("Only modules from the same build can be
# loaded" — seen 2026-12-17, bundled 8.2.2-0ubuntu1.17 vs system 1.18).
command -v qemu-system-x86_64 >/dev/null 2>&1 && exec qemu-system-x86_64 "$@"
Q=$HOME/uml-smoke/qemu-native/root
exec env LD_LIBRARY_PATH=$Q/usr/lib/x86_64-linux-gnu:$Q/lib/x86_64-linux-gnu \
  $Q/usr/bin/qemu-system-x86_64 \
  -L $Q/usr/share/qemu -L $Q/usr/share/seabios -L $Q/usr/share/ipxe/qemu \
  "$@"
