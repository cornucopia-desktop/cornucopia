
# cornucopia: the lock's screen on a text console; a serial console keeps dracut's prompt.
luks_open_interactive() {
	case $(cat /sys/class/tty/console/active) in
		# shellcheck disable=SC2086 # $4: cryptsetup's options, one word each
		*tty[0-9]) /usr/libexec/cornucopia/ttylock disk "$1" "$2" $4 && return ;;
	esac
	luks_open_plain "$@"
}
