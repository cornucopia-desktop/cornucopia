#!/bin/bash
# dracut module: ttylock asks for the disk's password. If it fails, dracut's own prompt does.

check() {
	require_binaries /usr/libexec/cornucopia/ttylock || return 1
	return 255  # only where dracut.conf.d adds it
}

depends() {
	echo crypt
}

install() {
	local library="$initdir/lib/dracut-crypt-lib.sh"
	grep -q '^luks_open_interactive()' "$library" || {
		derror "cornucopia: dracut has no luks_open_interactive to replace; its own prompt stays"
		return 1
	}
	inst /usr/libexec/cornucopia/ttylock
	cp -L /etc/localtime "$initdir/etc/localtime"  # the file, not its link
	sed -i 's/^luks_open_interactive()/luks_open_plain()/' "$library"
	cat "$moddir/ask.sh" >> "$library"
}
