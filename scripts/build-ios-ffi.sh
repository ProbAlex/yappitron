#!/usr/bin/env bash
# Builds crates/yap-ffi static archives for iOS device & simulator and packages them into
# app/ios/YapFfi/YapFfi.xcframework for consumption by the local YapFfi Swift package.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PACKAGE_DIR="$REPO_ROOT/app/ios/YapFfi"
INCLUDE_DIR="$PACKAGE_DIR/include"
XCFRAMEWORK_OUT="$PACKAGE_DIR/YapFfi.xcframework"

# Set YAP_IOS_SIM_X86_64=1 to also build x86_64-apple-ios and lipo a universal simulator archive.
INCLUDE_SIM_X86_64="${YAP_IOS_SIM_X86_64:-0}"
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-15.0}"

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: build-ios-ffi.sh must run on macOS with Xcode installed." >&2
    exit 1
fi

for tool in cargo xcodebuild lipo nm; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: required tool '$tool' not found on PATH." >&2
        exit 1
    fi
done

if [[ ! -f "$INCLUDE_DIR/yap_ffi.h" || ! -f "$INCLUDE_DIR/module.modulemap" ]]; then
    echo "error: expected FFI headers in $INCLUDE_DIR (yap_ffi.h and module.modulemap)." >&2
    exit 1
fi

# Disable Rust LTO bitcode emission for the iOS staticlib so Xcode's linker/nm never sees
# newer Rust LLVM bitcode attributes; also strip embedded bitcode from precompiled rust-std.
export CARGO_PROFILE_RELEASE_LTO=off
export RUSTFLAGS="${RUSTFLAGS:+${RUSTFLAGS} }-C embed-bitcode=no"

echo "Building yap-ffi for aarch64-apple-ios (device)..."
(
    cd "$REPO_ROOT"
    cargo build -p yap-ffi --release --target aarch64-apple-ios
)

echo "Building yap-ffi for aarch64-apple-ios-sim (Apple Silicon simulator)..."
(
    cd "$REPO_ROOT"
    cargo build -p yap-ffi --release --target aarch64-apple-ios-sim
)

DEVICE_LIB="$REPO_ROOT/target/aarch64-apple-ios/release/libyap_ffi.a"
SIM_ARM64_LIB="$REPO_ROOT/target/aarch64-apple-ios-sim/release/libyap_ffi.a"
SIM_LIB="$SIM_ARM64_LIB"

TEMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TEMP_DIR"' EXIT

if [[ "$INCLUDE_SIM_X86_64" == "1" ]]; then
    echo "Building yap-ffi for x86_64-apple-ios (Intel simulator)..."
    (
        cd "$REPO_ROOT"
        cargo build -p yap-ffi --release --target x86_64-apple-ios
    )
    SIM_X86_LIB="$REPO_ROOT/target/x86_64-apple-ios/release/libyap_ffi.a"
    SIM_LIB="$TEMP_DIR/libyap_ffi.a"
    lipo -create "$SIM_ARM64_LIB" "$SIM_X86_LIB" -output "$SIM_LIB"
fi

# Strip embedded LLVM bitcode sections (e.g. from precompiled rust-std/compiler_builtins) using
# Rust's matching llvm-objcopy so Apple's nm/ld never hit LLVM producer/reader attribute mismatches.
RUST_SYSROOT="$(rustc --print sysroot)"
RUST_HOST="$(rustc -vV | awk '/^host:/ { print $2 }')"
RUST_LLVM_BIN="$RUST_SYSROOT/lib/rustlib/$RUST_HOST/bin"
LLVM_OBJCOPY="${RUST_LLVM_BIN}/llvm-objcopy"
LLVM_NM="${RUST_LLVM_BIN}/llvm-nm"

if [[ -x "$LLVM_OBJCOPY" ]]; then
    echo "Stripping embedded __LLVM bitcode sections via $LLVM_OBJCOPY..."
    for lib in "$DEVICE_LIB" "$SIM_LIB"; do
        "$LLVM_OBJCOPY" \
            --remove-section=__LLVM,__bitcode \
            --remove-section=__LLVM,__cmdline \
            --remove-section=__LLVM,__bundle \
            "$lib"
        ranlib "$lib"
    done
fi

NM_BIN="nm"
if [[ -x "$LLVM_NM" ]]; then
    NM_BIN="$LLVM_NM"
fi

echo "Verifying exported C ABI symbols (yap_call, yap_free) via $NM_BIN..."
for lib in "$DEVICE_LIB" "$SIM_LIB"; do
    SYMBOLS="$("$NM_BIN" -gU "$lib")"
    for sym in _yap_call _yap_free; do
        if ! grep -q " $sym\$" <<<"$SYMBOLS"; then
            echo "error: symbol $sym missing from $lib" >&2
            exit 1
        fi
    done
done

echo "Creating $XCFRAMEWORK_OUT..."
rm -rf "$XCFRAMEWORK_OUT"
xcodebuild -create-xcframework \
    -library "$DEVICE_LIB" -headers "$INCLUDE_DIR" \
    -library "$SIM_LIB" -headers "$INCLUDE_DIR" \
    -output "$XCFRAMEWORK_OUT"

echo "iOS Rust FFI XCFramework complete: $XCFRAMEWORK_OUT"
