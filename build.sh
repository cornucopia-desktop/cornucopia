#!/bin/sh
# Builds all of fig. Runs in the build container, never on the host.
# (hole build-script :tags build) builds nothing; the build lines in iso/build-iso.sh's container step move here, and the ISO calls this.
# (hole release-tarball :tags build :needs (install-script build-floor wlroots-static)) makes no release; like kippsrv's, a fig-VERSION-linux-x86_64.tar.gz of the installed tree and install.sh, on GitHub.
# (hole xbps-package :tags build :needs (install-script deps-list)) makes no xbps package; xbps-create from install.sh's DESTDIR, xbps-rindex into a repo on the VPS that fig system takes.
set -eu
echo "build.sh: not written yet" >&2
exit 1
