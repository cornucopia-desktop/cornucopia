#!/bin/sh
# Boots the newest ISO in iso/out/, or the one named, in UEFI with a blank disk to install on. The
# window is the screen; a --test ISO's ttyS0 is this terminal.
#     run-qemu.sh [--save] [ISO]
#     run-qemu.sh --installed        the disk of the last run, with no ISO
# --save shares iso/out/save/ with a --test ISO as the live user's ~/Pictures, so screenshots land here.
# The guest gets the ISO and iso/out/disk.img, never a disk of this machine.
set -eu
out=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)/out
firmware=/usr/share/edk2/x64
[ -f "$firmware/OVMF_CODE.4m.fd" ] || { echo "run-qemu.sh: no $firmware/OVMF_CODE.4m.fd (edk2-ovmf)" >&2; exit 1; }
save=no
installed=no
case "${1:-}" in
	--save) save=yes; shift ;;
	--installed) installed=yes; shift ;;
esac

if [ "$installed" = yes ]; then
	[ -f "$out/disk.img" ] || { echo "run-qemu.sh: no $out/disk.img; install on it first" >&2; exit 1; }
	set --
else
	iso=${1:-$(ls -t "$out"/*.iso | head -n 1)}
	rm -f "$out/disk.img"
	truncate -s 32G "$out/disk.img"
	cp "$firmware/OVMF_VARS.4m.fd" "$out/efi-vars.fd"
	set -- -cdrom "$iso" -boot d
fi
if [ "$save" = yes ]; then
	mkdir -p "$out/save"
	set -- "$@" -virtfs "local,path=$out/save,mount_tag=save,security_model=none"
fi

exec qemu-system-x86_64 -machine q35 -enable-kvm -cpu host -smp 4 -m 4G \
	-drive "if=pflash,format=raw,readonly=on,file=$firmware/OVMF_CODE.4m.fd" \
	-drive "if=pflash,format=raw,file=$out/efi-vars.fd" \
	-drive "file=$out/disk.img,if=virtio,format=raw" \
	-vga std -display gtk -nic user,model=virtio-net-pci \
	-serial mon:stdio "$@"
