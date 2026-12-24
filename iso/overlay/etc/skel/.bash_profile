# The user's own programs, then mise's tools, for shells and for apps the session starts.
export PATH="$HOME/.local/bin:$HOME/.local/share/mise/shims:$PATH"
[ -f ~/.bashrc ] && . ~/.bashrc

# tty1 is the session. Its end logs out; if it fails, the shell stays.
if [ -z "${WAYLAND_DISPLAY:-}" ] && [ "$(tty)" = /dev/tty1 ]; then
	cornucopia-session && exit
	echo "cornucopia-session failed. Its log is ~/.local/state/cornucopia/session.log"
fi
