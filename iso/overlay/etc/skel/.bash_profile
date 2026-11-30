[ -f ~/.bashrc ] && . ~/.bashrc

# tty1 is the session. No exec: if it ends, the shell stays.
if [ -z "${WAYLAND_DISPLAY:-}" ] && [ "$(tty)" = /dev/tty1 ]; then
	cornucopia-session
	echo "cornucopia-session exited. Its log is ~/.local/state/cornucopia/session.log"
fi
