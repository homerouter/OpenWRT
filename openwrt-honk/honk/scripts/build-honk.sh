#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# Self-contained cross-build of atpd-project/honk (honk-ebpf + honk-core)
# invoked directly from OpenWrt package Build/Compile.
set -euo pipefail

if [ "$#" -lt 4 ]; then
    echo "usage: $0 <openwrt-arch> <src-dir> <out-bin> <dl-dir>" >&2
    exit 2
fi

ARCH="$1"
SRC_DIR="$2"
OUT_BIN="$3"
DL_DIR="$4"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Apply OpenWrt packaging patches idempotently onto cloned honk source.
if [ -d "$PKG_DIR/patches" ]; then
    for patch in "$PKG_DIR"/patches/*.patch; do
        [ -f "$patch" ] || continue
        if git -C "$SRC_DIR" apply --reverse --check "$patch" >/dev/null 2>&1; then
            echo "Patch already applied: $(basename "$patch")"
        else
            echo "Applying patch: $(basename "$patch")"
            git -C "$SRC_DIR" apply --check "$patch"
            git -C "$SRC_DIR" apply "$patch"
        fi
    done
fi

# Isolate Cargo/CMake/Zig from OpenWrt cross-build environment variables.
unset CC CXX AR LD AS NM RANLIB STRIP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR MAKEFLAGS MFLAGS TARGET_CC TARGET_CXX

case "$ARCH" in
    aarch64*)
        RUST_TARGET="aarch64-unknown-linux-musl"
        ZIG_TARGET="aarch64-linux-musl"
        EXTRA_RUSTFLAGS=""
        ;;
    x86_64)
        RUST_TARGET="x86_64-unknown-linux-musl"
        ZIG_TARGET="x86_64-linux-musl"
        EXTRA_RUSTFLAGS=""
        ;;
    arm)
        RUST_TARGET="armv7-unknown-linux-musleabihf"
        ZIG_TARGET="arm-linux-musleabihf"
        EXTRA_RUSTFLAGS=" --cfg musl32_time64"
        ;;
    *)
        echo "ERROR: unsupported OpenWrt ARCH '$ARCH' for honk" >&2
        exit 1
        ;;
esac

TOOLS_DIR="$DL_DIR/honk-build-tools"
mkdir -p "$TOOLS_DIR/bin"
export CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}"
export RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}"
export PATH="$TOOLS_DIR/bin:$CARGO_HOME/bin:$PATH"

# 1. Ensure rustup/cargo
if ! command -v rustup >/dev/null 2>&1; then
    curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain none
fi

# 2. Ensure Zig 0.14.1 (cached in DL_DIR)
ZIG_VERSION="0.14.1"
ZIG_DIR="$TOOLS_DIR/zig-x86_64-linux-$ZIG_VERSION"
if [ ! -x "$ZIG_DIR/zig" ]; then
    ZIG_TAR="$TOOLS_DIR/zig-x86_64-linux-$ZIG_VERSION.tar.xz"
    test -f "$ZIG_TAR" || curl -fsSL --retry 5 --retry-all-errors --retry-delay 5 \
        -o "$ZIG_TAR" "https://ziglang.org/download/$ZIG_VERSION/zig-x86_64-linux-$ZIG_VERSION.tar.xz"
    tar -xJf "$ZIG_TAR" -C "$TOOLS_DIR"
fi
test -x "$ZIG_DIR/zig"
ln -sf "$ZIG_DIR/zig" "$TOOLS_DIR/bin/zig"

# 3. Ensure pinned bpf-linker (cached in DL_DIR)
# shellcheck source=/dev/null
source "$SRC_DIR/.github/ci/pins.env"
BPF_LINKER_ARCHIVE="$TOOLS_DIR/bpf-linker-$BPF_LINKER_VERSION.tar.zst"
if [ ! -x "$TOOLS_DIR/bin/bpf-linker" ]; then
    test -f "$BPF_LINKER_ARCHIVE" || curl -fsSL --retry 5 --retry-all-errors --retry-delay 5 \
        -o "$BPF_LINKER_ARCHIVE" \
        "https://github.com/aya-rs/bpf-linker/releases/download/v$BPF_LINKER_VERSION/bpf-linker-x86_64-unknown-linux-musl.tar.zst"
    echo "$BPF_LINKER_SHA256  $BPF_LINKER_ARCHIVE" | sha256sum -c -
    zstd -dc "$BPF_LINKER_ARCHIVE" | tar -xf - -C "$TOOLS_DIR/bin"
    chmod +x "$TOOLS_DIR/bin/bpf-linker"
fi

# 4. Install required Rust toolchains from honk source pins
HOST_TOOLCHAIN="$(sed -n 's/^channel = "\([^"]*\)"/\1/p' "$SRC_DIR/rust-toolchain.toml")"
EBPF_TOOLCHAIN="$(sed -n 's/^channel = "\([^"]*\)"/\1/p' "$SRC_DIR/crates/honk-ebpf/rust-toolchain.toml")"
rustup toolchain install "$HOST_TOOLCHAIN" --profile minimal --target "$RUST_TARGET"
rustup toolchain install "$EBPF_TOOLCHAIN" --profile minimal --component rust-src --component llvm-tools

# 5. Build and verify honk-ebpf object (embedded into honk-core by build.rs)
(
    cd "$SRC_DIR/crates/honk-ebpf"
    cargo +"$EBPF_TOOLCHAIN" build --locked --release -Zbuild-std=core --target bpfel-unknown-none
    SYSROOT="$(rustc +"$EBPF_TOOLCHAIN" --print sysroot)"
    OBJCOPY="$(find "$SYSROOT" -name rust-objcopy -type f | head -n 1)"
    OBJECT="target/bpfel-unknown-none/release/honk-ebpf"
    LD_LIBRARY_PATH="$SYSROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
        "$OBJCOPY" --remove-section='.debug_*' --remove-section='.rel.debug_*' "$OBJECT"
    readelf -S "$OBJECT" | grep -q '\.BTF'
    printf '%s' "$EBPF_TOOLCHAIN" > "${OBJECT}.toolchain"
)

# 6. Locate libclang for boring-sys bindgen if not already set
if [ -z "${LIBCLANG_PATH:-}" ]; then
    for d in /usr/lib/llvm-*/lib /usr/lib/x86_64-linux-gnu; do
        if ls "$d"/libclang*.so* >/dev/null 2>&1; then
            export LIBCLANG_PATH="$d"
            break
        fi
    done
fi

# 7. Cross-compile honk-core static musl binary
LUPPER="$(printf '%s' "$RUST_TARGET" | tr 'a-z-' 'A-Z_')"
TARGET_UNDER="${RUST_TARGET//-/_}"

export ZIGCC_TARGET="$ZIG_TARGET"
export "CC_${TARGET_UNDER}=$SCRIPT_DIR/zigcc"
export "CXX_${TARGET_UNDER}=$SCRIPT_DIR/zigcxx"
export "CARGO_TARGET_${LUPPER}_LINKER=$SCRIPT_DIR/zigcc"
export "CARGO_TARGET_${LUPPER}_RUSTFLAGS=-C link-self-contained=no${EXTRA_RUSTFLAGS}"
BINDGEN_EXTRA_CLANG_ARGS="$("$SCRIPT_DIR/zig-bindgen-env" "$ZIG_TARGET")"
export BINDGEN_EXTRA_CLANG_ARGS

(
    cd "$SRC_DIR"
    cargo +"$HOST_TOOLCHAIN" build --locked --release -p honk-core \
        --no-default-features --features clash-api,native-api,ebpf,rprx \
        --target "$RUST_TARGET"
)

BUILT_BIN="$SRC_DIR/target/$RUST_TARGET/release/honk-core"
test -x "$BUILT_BIN"
install -m 0755 "$BUILT_BIN" "$OUT_BIN"
ls -lh "$OUT_BIN"
