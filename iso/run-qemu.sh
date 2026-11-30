#!/bin/sh
# Boots the newest ISO in iso/out/, or the one named. The window is the screen; ttyS0 is this terminal.
#     run-qemu.sh [--save] [ISO]
# --save shares iso/out/save/ with the VM as the live user's ~/Pictures, so screenshots land here.
set -eu
out=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)/out
save=no
if [ "${1:-}" = --save ]; then
	save=yes
	shift
fi
iso=${1:-$(ls -t "$out"/*.iso | head -n 1)}

set --
if [ "$save" = yes ]; then
	mkdir -p "$out/save"
	set -- -virtfs "local,path=$out/save,mount_tag=save,security_model=none"
fi

exec qemu-system-x86_64 -enable-kvm -cpu host -smp 4 -m 4G \
	-vga std -display gtk -nic user,model=virtio-net-pci \
	-serial mon:stdio \
	-cdrom "$iso" -boot d "$@"
