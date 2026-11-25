# (hole oranger-build-script :tags build) dwl's Makefile, the one make in a sh repo (user, 2026-11-25: not half shell, half make); it should become oranger/build.sh like the libs'.
.POSIX:

include config.mk

# everything the build makes
BUILD = build
# kipp's reference client and our forms, base16 and shapes readers, compiled in
KIPP = ../vendor/kipp
FORMS = ../libforms
BASE16 = ../libbase16
SHAPES = ../libshapes
ICONS = ../libicons
# sc2's cell font, and the FreeType it is built with, so glyphs match sc2's
SC2HOST = ../vendor/sc2/host
FREETYPE = ../vendor/freetype

# flags for compiling
DWLCPPFLAGS = -Isrc -I$(KIPP) -I$(FORMS) -I$(BASE16) -I$(SHAPES) -I$(ICONS) -I$(SC2HOST) -I$(FREETYPE)/include -I$(BUILD) -I$(BUILD)/wayland-gen -DWLR_USE_UNSTABLE -D_POSIX_C_SOURCE=200809L \
	-DVERSION=\"$(VERSION)\" $(XWAYLAND)
DWLDEVCFLAGS = -g -Wpedantic -Wall -Wextra -Wdeclaration-after-statement \
	-Wno-unused-parameter -Wshadow -Wunused-macros -Werror=strict-prototypes \
	-Werror=implicit -Werror=return-type -Werror=incompatible-pointer-types \
	-Wfloat-conversion

# CFLAGS / LDFLAGS
PKGS      = wayland-server xkbcommon libinput $(XLIBS)
DWLCFLAGS = `$(PKG_CONFIG) --cflags $(PKGS)` $(WLR_INCS) $(DWLCPPFLAGS) $(DWLDEVCFLAGS) $(CFLAGS)
LDLIBS    = `$(PKG_CONFIG) --libs $(PKGS)` $(WLR_LIBS) -lm $(LIBS)

# wayland-scanner output. Generated, gitignored, never edited.
GEN = $(BUILD)/wayland-gen/cursor-shape-v1-protocol.h \
	$(BUILD)/wayland-gen/pointer-constraints-unstable-v1-protocol.h \
	$(BUILD)/wayland-gen/wlr-layer-shell-unstable-v1-protocol.h \
	$(BUILD)/wayland-gen/wlr-output-power-management-unstable-v1-protocol.h \
	$(BUILD)/wayland-gen/xdg-shell-protocol.h

SRC = src/main.c src/output.c src/layer.c src/lock.c src/input.c src/client.c src/draw.c src/drop.c src/items.c src/itemfiles.c \
	src/layout.c src/step.c src/config.c src/report.c src/tabrow.c src/tray.c src/util.c
# FreeType's unity files for the modules in $(SC2HOST)/freetype_modules.h, as sc2's build.sh lists them
FREETYPEFILES = base/ftsystem.c base/ftinit.c base/ftdebug.c base/ftbase.c base/ftbitmap.c base/ftsynth.c \
	base/ftmm.c gzip/ftgzip.c sfnt/sfnt.c truetype/truetype.c cff/cff.c psaux/psaux.c psnames/psnames.c \
	pshinter/pshinter.c autofit/autofit.c smooth/smooth.c
FREETYPEOBJ = $(FREETYPEFILES:%.c=$(BUILD)/freetype/%.o)
ICONSOBJ = $(BUILD)/icons/icons.o $(BUILD)/icons/path.o $(BUILD)/icons/image.o
OBJ = $(SRC:src/%.c=$(BUILD)/%.o) $(BUILD)/kipp.o $(BUILD)/forms.o $(BUILD)/base16.o $(BUILD)/shapes.o $(BUILD)/font.o \
	$(ICONSOBJ) $(FREETYPEOBJ)

all: $(BUILD)/oranger
$(BUILD)/oranger: $(OBJ)
	$(CC) $(OBJ) $(DWLCFLAGS) $(LDFLAGS) $(LDLIBS) -o $@
$(BUILD)/%.o: src/%.c src/oranger.h src/client.h src/items.h src/util.h config.mk $(GEN)
	$(CC) $(CPPFLAGS) $(DWLCFLAGS) -o $@ -c $<
# config.c embeds these
$(BUILD)/config.o: oranger.conf ../global.conf ../vendor/base16/gruvbox-dark.yaml $(FORMS)/forms.h $(BASE16)/base16.h

$(BUILD)/kipp.o: $(KIPP)/kipp.c $(KIPP)/kipp.h
	$(CC) $(CPPFLAGS) $(CFLAGS) -o $@ -c $(KIPP)/kipp.c
$(BUILD)/forms.o: $(FORMS)/forms.c $(FORMS)/forms.h
	$(CC) -std=c23 -D_GNU_SOURCE $(CPPFLAGS) $(CFLAGS) -o $@ -c $(FORMS)/forms.c
$(BUILD)/base16.o: $(BASE16)/base16.c $(BASE16)/base16.h
	$(CC) -std=c23 -D_GNU_SOURCE $(CPPFLAGS) $(CFLAGS) -o $@ -c $(BASE16)/base16.c
$(BUILD)/shapes.o: $(SHAPES)/shapes.c $(SHAPES)/shapes.h
	$(CC) -std=c23 -D_GNU_SOURCE $(CPPFLAGS) $(CFLAGS) -o $@ -c $(SHAPES)/shapes.c
$(BUILD)/font.o: $(SC2HOST)/font.c $(SC2HOST)/font.h
	$(CC) -std=c23 -I$(FREETYPE)/include $(CPPFLAGS) $(CFLAGS) -o $@ -c $(SC2HOST)/font.c
$(BUILD)/icons/%.o: $(ICONS)/%.c $(ICONS)/icons.h $(ICONS)/common.h
	mkdir -p $(BUILD)/icons
	$(CC) -std=c23 -D_GNU_SOURCE -isystem ../vendor/stb -isystem ../vendor/nanosvg $(CPPFLAGS) $(CFLAGS) -o $@ -c $<
$(BUILD)/freetype/%.o: $(FREETYPE)/src/%.c
	mkdir -p $(@D)
	$(CC) -DFT2_BUILD_LIBRARY -DFT_CONFIG_MODULES_H='"freetype_modules.h"' -I$(FREETYPE)/include -I$(SC2HOST) \
		$(CPPFLAGS) $(CFLAGS) -o $@ -c $<

# wayland-scanner is a tool which generates C headers and rigging for Wayland
# protocols, which are specified in XML. wlroots requires you to rig these up
# to your build system yourself and provide them in the include path.
WAYLAND_SCANNER   = `$(PKG_CONFIG) --variable=wayland_scanner wayland-scanner`
WAYLAND_PROTOCOLS = `$(PKG_CONFIG) --variable=pkgdatadir wayland-protocols`

$(BUILD)/wayland-gen/cursor-shape-v1-protocol.h:
	mkdir -p $(BUILD)/wayland-gen
	$(WAYLAND_SCANNER) enum-header \
		$(WAYLAND_PROTOCOLS)/staging/cursor-shape/cursor-shape-v1.xml $@
$(BUILD)/wayland-gen/pointer-constraints-unstable-v1-protocol.h:
	mkdir -p $(BUILD)/wayland-gen
	$(WAYLAND_SCANNER) enum-header \
		$(WAYLAND_PROTOCOLS)/unstable/pointer-constraints/pointer-constraints-unstable-v1.xml $@
$(BUILD)/wayland-gen/wlr-layer-shell-unstable-v1-protocol.h:
	mkdir -p $(BUILD)/wayland-gen
	$(WAYLAND_SCANNER) enum-header \
		protocols/wlr-layer-shell-unstable-v1.xml $@
$(BUILD)/wayland-gen/wlr-output-power-management-unstable-v1-protocol.h:
	mkdir -p $(BUILD)/wayland-gen
	$(WAYLAND_SCANNER) server-header \
		protocols/wlr-output-power-management-unstable-v1.xml $@
$(BUILD)/wayland-gen/xdg-shell-protocol.h:
	mkdir -p $(BUILD)/wayland-gen
	$(WAYLAND_SCANNER) server-header \
		$(WAYLAND_PROTOCOLS)/stable/xdg-shell/xdg-shell.xml $@

clean:
	rm -rf $(BUILD)

dist: clean
	mkdir -p oranger-$(VERSION)
	cp -R LICENSE LICENSE.dwm LICENSE.sway LICENSE.tinywl Makefile README.md config.mk oranger.conf \
		src protocols oranger.1 oranger.desktop wm-oranger.lua oranger-$(VERSION)
	tar -caf oranger-$(VERSION).tar.gz oranger-$(VERSION)
	rm -rf oranger-$(VERSION)

install: $(BUILD)/oranger
	mkdir -p $(DESTDIR)$(PREFIX)/bin
	rm -f $(DESTDIR)$(PREFIX)/bin/oranger
	cp -f $(BUILD)/oranger $(DESTDIR)$(PREFIX)/bin
	chmod 755 $(DESTDIR)$(PREFIX)/bin/oranger
	mkdir -p $(DESTDIR)$(MANDIR)/man1
	cp -f oranger.1 $(DESTDIR)$(MANDIR)/man1
	chmod 644 $(DESTDIR)$(MANDIR)/man1/oranger.1
	mkdir -p $(DESTDIR)$(DATADIR)/wayland-sessions
	cp -f oranger.desktop $(DESTDIR)$(DATADIR)/wayland-sessions/oranger.desktop
	chmod 644 $(DESTDIR)$(DATADIR)/wayland-sessions/oranger.desktop
	mkdir -p $(DESTDIR)$(DATADIR)/kippsrv/sources.d
	cp -f wm-oranger.lua $(DESTDIR)$(DATADIR)/kippsrv/sources.d/wm-oranger.lua
	chmod 644 $(DESTDIR)$(DATADIR)/kippsrv/sources.d/wm-oranger.lua
uninstall:
	rm -f $(DESTDIR)$(PREFIX)/bin/oranger $(DESTDIR)$(MANDIR)/man1/oranger.1 \
		$(DESTDIR)$(DATADIR)/wayland-sessions/oranger.desktop \
		$(DESTDIR)$(DATADIR)/kippsrv/sources.d/wm-oranger.lua
