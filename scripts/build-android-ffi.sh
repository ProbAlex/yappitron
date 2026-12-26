#!/usr/bin/env bash
# Builds crates/yap-ffi for Android ABIs via cargo-ndk with 16 KB ELF page alignment
# (Android 15+ / Google Play requirement) and verifies every produced .so via readelf.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="$REPO_ROOT/app/android/app/src/main/jniLibs"

# Space-separated ABIs (e.g. "arm64-v8a x86_64" or "arm64-v8a x86_64 armeabi-v7a").
ABIS="${YAP_ANDROID_ABIS:-arm64-v8a x86_64}"
ANDROID_PLATFORM="${YAP_ANDROID_PLATFORM:-24}"
RUST_PROFILE="${YAP_RUST_PROFILE:-release}"

if ! command -v cargo >/dev/null 2>&1; then
    echo "error: cargo is not installed or not on PATH." >&2
    exit 1
fi

if ! command -v cargo-ndk >/dev/null 2>&1; then
    echo "error: cargo-ndk is not installed. Install with: cargo install cargo-ndk" >&2
    exit 1
fi

READELF_BIN=""
if command -v readelf >/dev/null 2>&1; then
    READELF_BIN="readelf"
elif command -v llvm-readelf >/dev/null 2>&1; then
    READELF_BIN="llvm-readelf"
elif [[ -n "${ANDROID_NDK_HOME:-}" ]]; then
    CANDIDATE="$(find "$ANDROID_NDK_HOME" -name llvm-readelf -type f 2>/dev/null | head -n 1 || true)"
    if [[ -n "$CANDIDATE" ]]; then
        READELF_BIN="$CANDIDATE"
    fi
fi

if [[ -z "$READELF_BIN" ]]; then
    echo "error: neither readelf nor llvm-readelf found to verify 16 KB ELF alignment." >&2
    exit 1
fi

mkdir -p "$OUT_DIR"

ABI_ARGS=()
for abi in $ABIS; do
    ABI_ARGS+=("-t" "$abi")
done

PROFILE_ARGS=()
if [[ "$RUST_PROFILE" == "release" ]]; then
    PROFILE_ARGS+=("--release")
elif [[ "$RUST_PROFILE" != "dev" && "$RUST_PROFILE" != "debug" ]]; then
    PROFILE_ARGS+=("--profile" "$RUST_PROFILE")
fi

# Enforce 16 KB ELF LOAD segment alignment on 64-bit Android ABIs (Android 15+ / Google Play).
export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="${CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS:-} -C link-arg=-Wl,-z,max-page-size=16384"
export CARGO_TARGET_X86_64_LINUX_ANDROID_RUSTFLAGS="${CARGO_TARGET_X86_64_LINUX_ANDROID_RUSTFLAGS:-} -C link-arg=-Wl,-z,max-page-size=16384"

echo "Building yap-ffi for Android ABIs ($ABIS) at API $ANDROID_PLATFORM ($RUST_PROFILE)..."
(
    cd "$REPO_ROOT"
    cargo ndk \
        "${ABI_ARGS[@]}" \
        -p "$ANDROID_PLATFORM" \
        -o "$OUT_DIR" \
        build -p yap-ffi "${PROFILE_ARGS[@]}"
)

echo "Verifying 16 KB ELF LOAD segment alignment via $READELF_BIN..."
for abi in $ABIS; do
    SO_PATH="$OUT_DIR/$abi/libyap_ffi.so"
    if [[ ! -f "$SO_PATH" ]]; then
        echo "error: expected output library missing: $SO_PATH" >&2
        exit 1
    fi

    # 32-bit armeabi-v7a does not use 64-bit 16 KB pages, but check alignment on 64-bit ABIs strictly.
    if [[ "$abi" == "arm64-v8a" || "$abi" == "x86_64" ]]; then
        LOAD_COUNT=0
        while IFS= read -r align; do
            [[ -z "$align" ]] && continue
            LOAD_COUNT=$((LOAD_COUNT + 1))
            align_dec=$((align))
            if (( align_dec < 16384 )); then
                echo "error: $SO_PATH has LOAD segment with alignment $align ($align_dec bytes < 16384)." >&2
                exit 1
            fi
        done < <("$READELF_BIN" -lW "$SO_PATH" | awk '$1 == "LOAD" { print $NF }')

        if (( LOAD_COUNT == 0 )); then
            echo "error: no LOAD segments found in $SO_PATH." >&2
            exit 1
        fi
    fi

    echo "  OK: $SO_PATH (16 KB aligned)"
done

echo "Android Rust FFI build complete: $OUT_DIR"
