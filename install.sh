#!/bin/sh
# Installs what build.sh built into $DESTDIR$PREFIX.
# (hole install-script :tags build :needs build-script) installs nothing; the install lines in iso/build-iso.sh's container step move here, taking DESTDIR and PREFIX.
set -eu
echo "install.sh: not written yet" >&2
exit 1
