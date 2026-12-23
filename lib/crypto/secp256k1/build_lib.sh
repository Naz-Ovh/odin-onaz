#!/bin/sh
# Builds the libsecp256k1 binding artifacts next to this script from pinned
# libsecp256k1 v0.8.0 C sources plus the local shim (c/shim.c). See README.md.
#
# Modes:
#   sh build_lib.sh [native]  -> lib/libonaz_secp256k1.a (POSIX native)
#   sh build_lib.sh wasm      -> lib/libonaz_secp256k1.wasm.o (js_wasm32)
#
# Native mode flags: C11, ENABLE_MODULE_RECOVERY=1, ENABLE_MODULE_ECDH=1,
# ECMULT_WINDOW_SIZE=15, COMB_BLOCKS=43, COMB_TEETH=6 (the CMake default
# 86 KiB signing table; the shipped precomputed_ecmult_gen.c carries tables
# for (2,5), (11,6) and (43,6) only, and precomputed_ecmult.c requires
# ECMULT_WINDOW_SIZE <= 15). Linux/POSIX only: see README.md.
#
# Wasm mode compiles the same sources plus c/wasm_runtime.c for
# wasm32-unknown-unknown with clang --target=wasm32-unknown-unknown -O2
# -ffreestanding -nostdlib, then combines the objects with `wasm-ld -r` into
# one relocatable .wasm.o that Odin's `foreign import` links into
# -target:js_wasm32. It needs clang, wasm-ld, and the header-only
# vendor/libc-shim/include directory from the installed Odin tree (found via
# ODIN_ROOT or `odin root`). See README.md.
#
# Source directory, in order:
#   1. ONAZ_SECP256K1_DIR (fallback: SECP256K1_DIR) - an existing
#      libsecp256k1 v0.8.0 checkout containing src/secp256k1.c. A host app's
#      build (for example a justfile) may set this to its own fetched copy.
#   2. vendor/secp256k1-0.8.0 next to this script (packages/onaz/crypto/
#      secp256k1/vendor/ in a checkout) - drop a pinned v0.8.0 tree there;
#      that directory is git-ignored (see ../../.gitignore).
# If neither exists the script fails with a message naming both options.
# This script never downloads anything and has no dependencies beyond a C
# compiler (CC, default cc), ar, optionally ranlib, and in wasm mode clang,
# wasm-ld and Odin's libc-shim headers. Relative paths resolve against the
# caller's working directory. Every path is quoted, so spaces are safe.
#
# Rebuild rule: each artifact is reused only when its stamp
# (lib/.libonaz_secp256k1.source or lib/.libonaz_secp256k1.wasm.source,
# written by a successful build) records the same canonical source directory
# and no source is newer than the artifact. Switching ONAZ_SECP256K1_DIR
# therefore always rebuilds, even when the new sources carry older timestamps
# than the artifact.
set -eu

mode=${1:-native}
case "$mode" in
    native|wasm) ;;
    *)
        echo "build_lib.sh: unknown mode '$mode' (expected native or wasm)" >&2
        exit 1
        ;;
esac

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)

vendor=${ONAZ_SECP256K1_DIR:-${SECP256K1_DIR:-}}
if [ -z "$vendor" ]; then
    vendor="$script_dir/vendor/secp256k1-0.8.0"
fi
if [ ! -d "$vendor" ]; then
    echo "build_lib.sh: libsecp256k1 source directory not found: $vendor" >&2
    echo "build_lib.sh: set ONAZ_SECP256K1_DIR to an existing pinned libsecp256k1 v0.8.0 directory containing src/secp256k1.c, or place one at $script_dir/vendor/secp256k1-0.8.0 (this script downloads nothing)." >&2
    exit 1
fi
vendor=$(CDPATH= cd -- "$vendor" && pwd -P)

out_dir="$script_dir/lib"
shim="$script_dir/c/shim.c"
wasm_runtime="$script_dir/c/wasm_runtime.c"

if [ "$mode" = native ]; then
    out="$out_dir/libonaz_secp256k1.a"
    stamp="$out_dir/.libonaz_secp256k1.source"
else
    out="$out_dir/libonaz_secp256k1.wasm.o"
    stamp="$out_dir/.libonaz_secp256k1.wasm.source"
fi

require_file() {
    if [ ! -f "$1" ]; then
        echo "build_lib.sh: missing source $1" >&2
        echo "build_lib.sh: set ONAZ_SECP256K1_DIR to an existing pinned libsecp256k1 v0.8.0 directory containing src/secp256k1.c, or place one at $script_dir/vendor/secp256k1-0.8.0 (this script downloads nothing)." >&2
        exit 1
    fi
}
require_file "$vendor/src/secp256k1.c"
require_file "$vendor/src/precomputed_ecmult.c"
require_file "$vendor/src/precomputed_ecmult_gen.c"
require_file "$vendor/include/secp256k1.h"
require_file "$vendor/include/secp256k1_recovery.h"
require_file "$vendor/include/secp256k1_ecdh.h"
require_file "$shim"
if [ "$mode" = wasm ]; then
    require_file "$wasm_runtime"
fi

if [ -f "$out" ] && [ -f "$stamp" ]; then
    stamp_vendor=$(cat "$stamp")
    if [ "$stamp_vendor" = "$vendor" ]; then
        stale=0
        for src in \
            "$vendor/src/secp256k1.c" \
            "$vendor/src/precomputed_ecmult.c" \
            "$vendor/src/precomputed_ecmult_gen.c" \
            "$vendor/include/secp256k1.h" \
            "$vendor/include/secp256k1_recovery.h" \
            "$vendor/include/secp256k1_ecdh.h" \
            "$shim" \
            "$script_dir/build_lib.sh"; do
            if [ "$src" -nt "$out" ]; then
                stale=1
                break
            fi
        done
        if [ "$mode" = wasm ] && [ "$wasm_runtime" -nt "$out" ]; then
            stale=1
        fi
        if [ "$stale" -eq 0 ]; then
            exit 0
        fi
    fi
fi

mkdir -p "$out_dir"
tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT INT TERM

if [ "$mode" = native ]; then
    cc=${CC:-cc}
    # One section per function and table, so the app link can drop unused ones.
    set -- -O2 -ffunction-sections -fdata-sections -fPIC -std=c11 -D_GNU_SOURCE -DENABLE_MODULE_RECOVERY=1 -DENABLE_MODULE_ECDH=1 -DECMULT_WINDOW_SIZE=15 -DCOMB_BLOCKS=43 -DCOMB_TEETH=6 -DSECP256K1_NO_API_VISIBILITY_ATTRIBUTES -I"$vendor/include" -I"$vendor/src"
    obj_secp256k1="$tmp_dir/secp256k1.o"
    obj_ecmult="$tmp_dir/precomputed_ecmult.o"
    obj_ecmult_gen="$tmp_dir/precomputed_ecmult_gen.o"
    obj_shim="$tmp_dir/shim.o"
    "$cc" "$@" -c "$vendor/src/secp256k1.c" -o "$obj_secp256k1"
    "$cc" "$@" -c "$vendor/src/precomputed_ecmult.c" -o "$obj_ecmult"
    "$cc" "$@" -c "$vendor/src/precomputed_ecmult_gen.c" -o "$obj_ecmult_gen"
    "$cc" "$@" -Wall -Wextra -c "$shim" -o "$obj_shim"

    tmp_out="$tmp_dir/libonaz_secp256k1.a"
    ar rcs "$tmp_out" "$obj_secp256k1" "$obj_ecmult" "$obj_ecmult_gen" "$obj_shim"
    if command -v ranlib >/dev/null 2>&1; then
        ranlib "$tmp_out"
    fi
    mv "$tmp_out" "$out"
else
    wasm_cc=${WASM_CC:-clang}
    if ! command -v "$wasm_cc" >/dev/null 2>&1; then
        echo "build_lib.sh: wasm mode needs clang (set WASM_CC or install clang with the wasm32 target)" >&2
        exit 1
    fi
    wasm_ld=${WASM_LD:-wasm-ld}
    if ! command -v "$wasm_ld" >/dev/null 2>&1; then
        echo "build_lib.sh: wasm mode needs wasm-ld (set WASM_LD or install LLVM's wasm-ld)" >&2
        exit 1
    fi
    odin_root=${ODIN_ROOT:-}
    if [ -z "$odin_root" ] && command -v odin >/dev/null 2>&1; then
        odin_root=$(odin root 2>/dev/null || true)
    fi
    wasm_include=""
    if [ -n "$odin_root" ] && [ -f "$odin_root/vendor/libc-shim/include/string.h" ]; then
        wasm_include="$odin_root/vendor/libc-shim/include"
    fi
    if [ -z "$wasm_include" ]; then
        echo "build_lib.sh: wasm mode needs Odin's vendor/libc-shim/include headers (set ODIN_ROOT or put odin on PATH)" >&2
        exit 1
    fi

    set -- --target=wasm32-unknown-unknown -O2 -ffreestanding -nostdlib -std=gnu11 -DENABLE_MODULE_RECOVERY=1 -DENABLE_MODULE_ECDH=1 -DECMULT_WINDOW_SIZE=15 -DCOMB_BLOCKS=43 -DCOMB_TEETH=6 -DSECP256K1_NO_API_VISIBILITY_ATTRIBUTES -DUSE_EXTERNAL_DEFAULT_CALLBACKS=1 -isystem "$wasm_include" -I"$vendor/include" -I"$vendor/src"
    obj_secp256k1="$tmp_dir/secp256k1.o"
    obj_ecmult="$tmp_dir/precomputed_ecmult.o"
    obj_ecmult_gen="$tmp_dir/precomputed_ecmult_gen.o"
    obj_shim="$tmp_dir/shim.o"
    obj_runtime="$tmp_dir/wasm_runtime.o"
    "$wasm_cc" "$@" -c "$vendor/src/secp256k1.c" -o "$obj_secp256k1"
    "$wasm_cc" "$@" -c "$vendor/src/precomputed_ecmult.c" -o "$obj_ecmult"
    "$wasm_cc" "$@" -c "$vendor/src/precomputed_ecmult_gen.c" -o "$obj_ecmult_gen"
    "$wasm_cc" "$@" -Wall -Wextra -c "$shim" -o "$obj_shim"
    "$wasm_cc" "$@" -fno-builtin -Wall -Wextra -c "$wasm_runtime" -o "$obj_runtime"

    tmp_out="$tmp_dir/libonaz_secp256k1.wasm.o"
    "$wasm_ld" -r -o "$tmp_out" "$obj_secp256k1" "$obj_ecmult" "$obj_ecmult_gen" "$obj_shim" "$obj_runtime"
    mv "$tmp_out" "$out"
fi

tmp_stamp="$tmp_dir/libonaz_secp256k1.source"
printf '%s\n' "$vendor" > "$tmp_stamp"
mv "$tmp_stamp" "$stamp"
