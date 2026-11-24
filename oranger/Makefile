.POSIX:

include config.mk

# everything the build makes
BUILD = build
# kipp's reference client, compiled in
KIPP = ../vendor/kipp

# flags for compiling
DWLCPPFLAGS = -Isrc -I$(KIPP) -I$(BUILD) -I$(BUILD)/wayland-gen -DWLR_USE_UNSTABLE -D_POSIX_C_SOURCE=200809L \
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

SRC = src/main.c src/output.c src/layer.c src/lock.c src/input.c src/client.c \
	src/layout.c src/step.c src/config.c src/report.c src/util.c
OBJ = $(SRC:src/%.c=$(BUILD)/%.o) $(BUILD)/kipp.o

all: $(BUILD)/oranger
$(BUILD)/oranger: $(OBJ)
	$(CC) $(OBJ) $(DWLCFLAGS) $(LDFLAGS) $(LDLIBS) -o $@
$(BUILD)/%.o: src/%.c src/oranger.h src/client.h src/util.h $(BUILD)/config.h config.mk $(GEN)
	$(CC) $(CPPFLAGS) $(DWLCFLAGS) -o $@ -c $<

$(BUILD)/kipp.o: $(KIPP)/kipp.c $(KIPP)/kipp.h
	$(CC) $(CPPFLAGS) $(CFLAGS) -o $@ -c $(KIPP)/kipp.c

$(BUILD)/config.h:
	mkdir -p $(BUILD)
	cp src/config.def.h $@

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
	cp -R LICENSE LICENSE.dwm LICENSE.sway LICENSE.tinywl Makefile README.md config.mk \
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
