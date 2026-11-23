[ -f ~/.bashrc ] && . ~/.bashrc

export XDG_CURRENT_DESKTOP=sway:wlroots XDG_SESSION_TYPE=wayland

# tty1 is the session. No exec: if sway dies, the shell stays with the log.
if [ -z "${WAYLAND_DISPLAY:-}" ] && [ "$(tty)" = /dev/tty1 ]; then
	dbus-run-session sway >~/.sway.log 2>&1
	echo "sway exited. Its output is in ~/.sway.log"
fi
