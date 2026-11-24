[ -f ~/.bashrc ] && . ~/.bashrc

export XDG_CURRENT_DESKTOP=oranger:wlroots XDG_SESSION_TYPE=wayland

# tty1 is the session. No exec: if oranger dies, the shell stays with the log.
if [ -z "${WAYLAND_DISPLAY:-}" ] && [ "$(tty)" = /dev/tty1 ]; then
	dbus-run-session oranger >~/.oranger.log 2>&1
	echo "oranger exited. Its output is in ~/.oranger.log"
fi
