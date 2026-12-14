#!/bin/sh
# Builds lib/libonaz_secp256k1.a (next to this script) from pinned
# libsecp256k1 v0.8.0 C sources plus the local shim (c/shim.c). See README.md.
# Flags: C11, ENABLE_MODULE_RECOVERY=1, ENABLE_MODULE_ECDH=1,
# ECMULT_WINDOW_SIZE=15, COMB_BLOCKS=43, COMB_TEETH=6 (the CMake default
# 86 KiB signing table; the shipped precomputed_ecmult_gen.c carries tables
# for (2,5), (11,6) and (43,6) only, and precomputed_ecmult.c requires
# ECMULT_WINDOW_SIZE <= 15). Linux/POSIX only: see README.md.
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
# compiler (CC, default cc), ar and optionally ranlib. Relative paths resolve
# against the caller's working directory. Every path is quoted, so spaces
# are safe.
#
# Rebuild rule: the archive is reused only when
# lib/.libonaz_secp256k1.source (written by a successful build) records the
# same canonical source directory and no source is newer than the archive.
# Switching ONAZ_SECP256K1_DIR therefore always rebuilds, even when the new
# sources carry older timestamps than the archive.
set -eu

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
out="$out_dir/libonaz_secp256k1.a"
stamp="$out_dir/.libonaz_secp256k1.source"
cc=${CC:-cc}
shim="$script_dir/c/shim.c"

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

if [ -f "$out" ] && [ -f "$stamp" ]; then
    stamp_vendor=$(cat "$stamp")
    if [ "$stamp_vendor" = "$vendor" ]; then
        if [ "$vendor/src/secp256k1.c" -nt "$out" ] ||
            [ "$vendor/src/precomputed_ecmult.c" -nt "$out" ] ||
            [ "$vendor/src/precomputed_ecmult_gen.c" -nt "$out" ] ||
            [ "$vendor/include/secp256k1.h" -nt "$out" ] ||
            [ "$vendor/include/secp256k1_recovery.h" -nt "$out" ] ||
            [ "$vendor/include/secp256k1_ecdh.h" -nt "$out" ] ||
            [ "$shim" -nt "$out" ] ||
            [ "$script_dir/build_lib.sh" -nt "$out" ]; then
            :
        else
            exit 0
        fi
    fi
fi

mkdir -p "$out_dir"
tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT INT TERM

set -- -O2 -fPIC -std=c11 -D_GNU_SOURCE -DENABLE_MODULE_RECOVERY=1 -DENABLE_MODULE_ECDH=1 -DECMULT_WINDOW_SIZE=15 -DCOMB_BLOCKS=43 -DCOMB_TEETH=6 -DSECP256K1_NO_API_VISIBILITY_ATTRIBUTES -I"$vendor/include" -I"$vendor/src"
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

tmp_stamp="$tmp_dir/libonaz_secp256k1.source"
printf '%s\n' "$vendor" > "$tmp_stamp"
mv "$tmp_stamp" "$stamp"
