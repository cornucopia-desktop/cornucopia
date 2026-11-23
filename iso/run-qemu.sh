#!/bin/sh
# Boots the newest ISO in iso/out/, or the one named. The window is the screen; ttyS0 is this terminal.
set -eu
out=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)/out
iso=${1:-$(ls -t "$out"/*.iso | head -n 1)}

# (hole iso-check :tags (build test) :needs iso-fig) no check; ttyS0 should show the session up and a kippsrv reader seeing oranger (Workstream A).
exec qemu-system-x86_64 -enable-kvm -cpu host -smp 4 -m 4G \
	-vga virtio -display gtk \
	-serial mon:stdio \
	-cdrom "$iso" -boot d
