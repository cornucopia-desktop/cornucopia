#!/bin/sh
# Builds build/oranger. Run ../build.sh once first: oranger links wlroots static from
# vendor/wlroots/build, libforms, libbase16, libshapes, libraster, liblock and libpiece, and sc2's font
# and FreeType objects, so its glyphs match sc2's.
set -eu
cd "$(dirname "$0")"
sc2=../vendor/sc2
libs=../libs
# The static wlroots, by its uninstalled pkg-config file: a distro's own changes ABI each minor version.
export PKG_CONFIG_PATH="../vendor/wlroots/build/meson-uninstalled${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
packages="wlroots-0.20 wayland-server xkbcommon libinput xcb xcb-icccm"
protocols=$(pkg-config --variable=pkgdatadir wayland-protocols)
version=$(cat VERSION)
mkdir -p build/wayland-gen
../tools/bake/build/bake .. src/oranger.conf build/oranger.conf
../tools/notices.sh build/NOTICES oranger dwl wlroots freetype go-mono stb bcdec kipp wallpaper

# scan KIND XML: one protocol header into build/wayland-gen.
scan() {
	wayland-scanner "$1" "$2" "build/wayland-gen/$(basename "$2" .xml)-protocol.h"
}
scan enum-header "$protocols/staging/cursor-shape/cursor-shape-v1.xml"
scan enum-header "$protocols/unstable/pointer-constraints/pointer-constraints-unstable-v1.xml"
scan enum-header src/protocols/wlr-layer-shell-unstable-v1.xml
scan server-header src/protocols/wlr-output-power-management-unstable-v1.xml
scan server-header "$protocols/stable/xdg-shell/xdg-shell.xml"

# dwl's flags. A small binary: the linker drops what nothing calls.
size="-Os -ffunction-sections -fdata-sections"
flags="-g $size -Wpedantic -Wall -Wextra -Wdeclaration-after-statement -Wno-unused-parameter -Wshadow
	-Wunused-macros -Werror=strict-prototypes -Werror=implicit -Werror=return-type
	-Werror=incompatible-pointer-types -Wfloat-conversion
	-DWLR_USE_UNSTABLE -D_POSIX_C_SOURCE=200809L -DVERSION=\"$version\" -DXWAYLAND
	-Isrc -Ibuild/wayland-gen -I../vendor/kipp -I../vendor/forms/libforms/src -I$libs/libbase16/src -I$libs/libshapes/src -I$libs/liblock/src -I$libs/libraster/src -I$libs/libpiece/src
	-I$sc2/host -I$sc2/vendor/freetype/include $(pkg-config --cflags $packages)"

objects="build/kipp.o"
${CC:-cc} $size -c ../vendor/kipp/kipp.c -o build/kipp.o
compiles=""
for source in src/*.c; do
	object="build/$(basename "$source" .c).o"
	${CC:-cc} $flags -c "$source" -o "$object" &
	compiles="$compiles $!"
	objects="$objects $object"
done
for compile in $compiles; do
	wait "$compile"
done

# FreeType's modules in sc2's host/freetype_modules.h, as libs/libsc2ui/build.sh takes them.
for name in font ftsystem ftinit ftdebug ftbase ftbitmap ftsynth ftmm ftgzip sfnt truetype cff psaux psnames \
	pshinter autofit smooth; do
	objects="$objects $sc2/build/objects/$name.o"
done
${CC:-cc} $objects $libs/libbase16/build/libbase16.a $libs/libshapes/build/libshapes.a \
	$libs/libraster/build/libraster.a $libs/liblock/build/liblock.a $libs/libpiece/build/libpiece.a ../vendor/forms/libforms/build/libforms.a -Wl,--gc-sections $(pkg-config --libs $packages) -lpam -lm -pthread -o build/oranger
