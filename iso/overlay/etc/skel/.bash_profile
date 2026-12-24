# The user's own programs, then mise's tools, for shells and for apps the session starts.
export PATH="$HOME/.local/bin:$HOME/.local/share/mise/shims:$PATH"
[ -f ~/.bashrc ] && . ~/.bashrc

# (hole iso-greetd :tags (distro post-release-feature) :sev gap) tty1's getty autologin starts the session from here; greetd with tuigreet should, as a dinit service on vt 1, with initial_session for the live user.
# tty1 is the session. No exec: if it ends, the shell stays.
if [ -z "${WAYLAND_DISPLAY:-}" ] && [ "$(tty)" = /dev/tty1 ]; then
	cornucopia-session
	echo "cornucopia-session exited. Its log is ~/.local/state/cornucopia/session.log"
fi
