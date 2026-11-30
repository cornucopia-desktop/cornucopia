# The Void build host. Everything cornucopia compiles is built in here, never on the
# host: Void's glibc can be older than the host's.
FROM ghcr.io/void-linux/void-glibc-full:latest

# Lines: toolchain, oranger and its static wlroots (Xwayland and hwids for their pkg-config files), sc2, mklive,
# dinit-void.
# (hole docker-toolchain :tags (build pre-release) :sev blocker) no rust or cargo, so pearuser/build.sh's cargo build fails and release.yml cannot build.
RUN xbps-install -Syu xbps && xbps-install -Syu && xbps-install -y \
        base-devel bash git curl tar xz pkg-config clang llvm meson ninja python3 \
        wlroots0.20-devel wayland-devel wayland-protocols libxkbcommon-devel libinput-devel \
        libxcb-devel xcb-util-wm-devel xorg-server-xwayland hwids \
        Vulkan-Headers vulkan-loader-devel shaderc \
        lzo e2fsprogs dosfstools squashfs-tools xorriso mtools \
        libkmod-devel libcap-devel acl-devel libxslt docbook-xsl \
    && xbps-remove -Oy

# Void has no odin. The same release as the host's.
# (hole docker-toolchain) dev-2026-10, though the host builds with dev-2026-11a, so a host build does not prove the container's.
ARG ODIN_VERSION=dev-2026-10
RUN mkdir -p /opt/odin \
    && curl -fsSL "https://github.com/odin-lang/Odin/releases/download/$ODIN_VERSION/odin-linux-amd64-$ODIN_VERSION.tar.gz" \
        | tar -xz -C /opt/odin --strip-components=1 \
    && ln -s /opt/odin/odin /usr/local/bin/odin \
    && odin version

# figer's libghostty-vt is built with zig, at the host's version.
ARG ZIG_VERSION=0.17.1
RUN mkdir -p /opt/zig \
    && curl -fsSL "https://ziglang.org/download/$ZIG_VERSION/zig-x86_64-linux-$ZIG_VERSION.tar.xz" \
        | tar -xJ -C /opt/zig --strip-components=1 \
    && ln -s /opt/zig/zig /usr/local/bin/zig \
    && zig version

WORKDIR /work
