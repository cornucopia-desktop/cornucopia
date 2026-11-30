# The Void build host. Everything cornucopia compiles is built in here, never on the
# host: Void's glibc can be older than the host's.
FROM ghcr.io/void-linux/void-glibc-full:latest

# Lines: toolchain, oranger and its static wlroots (Xwayland and hwids for their pkg-config files), sc2, mklive,
# dinit-void.
RUN xbps-install -Syu xbps && xbps-install -Syu && xbps-install -y \
        base-devel bash git curl tar xz pkg-config clang llvm meson ninja python3 \
        wlroots0.20-devel wayland-devel wayland-protocols libxkbcommon-devel libinput-devel \
        libxcb-devel xcb-util-wm-devel xorg-server-xwayland hwids \
        Vulkan-Headers vulkan-loader-devel shaderc \
        lzo e2fsprogs dosfstools squashfs-tools xorriso mtools \
        libkmod-devel libcap-devel acl-devel libxslt docbook-xsl \
    && xbps-remove -Oy

# Void has no odin. The same release as the host's.
ARG ODIN_VERSION=dev-2026-11a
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

# pearuser's hatchzip, fff and helix, at the host's rustup toolchain.
ARG RUST_VERSION=1.100.0
ENV RUSTUP_HOME=/opt/rustup CARGO_HOME=/opt/cargo PATH=/opt/cargo/bin:$PATH
RUN curl -fsSL -o /tmp/rustup-init https://static.rust-lang.org/rustup/dist/x86_64-unknown-linux-gnu/rustup-init \
    && chmod +x /tmp/rustup-init \
    && /tmp/rustup-init -y --no-modify-path --profile minimal --default-toolchain "$RUST_VERSION" \
    && rm /tmp/rustup-init \
    && cargo --version

WORKDIR /work
