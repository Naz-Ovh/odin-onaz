#!/bin/sh
# Builds lib/libfdm_qjs.a (next to this script) from pinned quickjs-ng 0.17.0 C sources
# plus the local shim (c/shim.c). Flags mirror crates/fdm-js/build.rs (C11,
# QUICKJS_NG_BUILD, _GNU_SOURCE). Linux/POSIX only: see README.md.
#
# Source directory: ONAZ_QUICKJS_NG_DIR (fallback: QUICKJS_NG_DIR) must point at an
# existing quickjs-ng 0.17.0 checkout containing quickjs.c. When neither is set, the
# in-repo default next to a copied packages/ tree is used:
#   <repo>/crates/fdm-js/vendor/quickjs-ng-0.17.0/
# This script never downloads anything and has no dependencies beyond a C compiler
# (CC, default cc), ar and optionally ranlib. Relative paths resolve against the
# caller's working directory. Every path is quoted, so spaces are safe.
#
# Rebuild rule: the archive is reused only when lib/.libfdm_qjs.source (written by a
# successful build) records the same canonical source directory and no source is
# newer than the archive. Switching ONAZ_QUICKJS_NG_DIR therefore always rebuilds,
# even when the new sources carry older timestamps than the archive.
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH= cd -- "$script_dir/../.." && pwd -P)

vendor=${ONAZ_QUICKJS_NG_DIR:-${QUICKJS_NG_DIR:-}}
if [ -z "$vendor" ]; then
    vendor="$root/crates/fdm-js/vendor/quickjs-ng-0.17.0"
fi
if [ ! -d "$vendor" ]; then
    echo "build_lib.sh: QuickJS source directory not found: $vendor" >&2
    echo "build_lib.sh: set ONAZ_QUICKJS_NG_DIR to an existing pinned quickjs-ng 0.17.0 directory containing quickjs.c (this script downloads nothing)." >&2
    exit 1
fi
vendor=$(CDPATH= cd -- "$vendor" && pwd -P)

out_dir="$script_dir/lib"
out="$out_dir/libfdm_qjs.a"
stamp="$out_dir/.libfdm_qjs.source"
cc=${CC:-cc}
shim="$script_dir/c/shim.c"

require_file() {
    if [ ! -f "$1" ]; then
        echo "build_lib.sh: missing source $1" >&2
        echo "build_lib.sh: point ONAZ_QUICKJS_NG_DIR at an existing pinned quickjs-ng 0.17.0 directory containing quickjs.c (this script downloads nothing)." >&2
        exit 1
    fi
}
require_file "$vendor/quickjs.c"
require_file "$vendor/dtoa.c"
require_file "$vendor/libregexp.c"
require_file "$vendor/libunicode.c"
require_file "$vendor/quickjs.h"
require_file "$shim"

if [ -f "$out" ] && [ -f "$stamp" ]; then
    stamp_vendor=$(cat "$stamp")
    if [ "$stamp_vendor" = "$vendor" ]; then
        if [ "$vendor/quickjs.c" -nt "$out" ] ||
            [ "$vendor/dtoa.c" -nt "$out" ] ||
            [ "$vendor/libregexp.c" -nt "$out" ] ||
            [ "$vendor/libunicode.c" -nt "$out" ] ||
            [ "$vendor/quickjs.h" -nt "$out" ] ||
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

set -- -O2 -fPIC -std=c11 -D_GNU_SOURCE -DQUICKJS_NG_BUILD -funsigned-char -I"$vendor"
obj_quickjs="$tmp_dir/quickjs.o"
obj_dtoa="$tmp_dir/dtoa.o"
obj_libregexp="$tmp_dir/libregexp.o"
obj_libunicode="$tmp_dir/libunicode.o"
obj_shim="$tmp_dir/shim.o"
"$cc" "$@" -c "$vendor/quickjs.c" -o "$obj_quickjs"
"$cc" "$@" -c "$vendor/dtoa.c" -o "$obj_dtoa"
"$cc" "$@" -c "$vendor/libregexp.c" -o "$obj_libregexp"
"$cc" "$@" -c "$vendor/libunicode.c" -o "$obj_libunicode"
"$cc" "$@" -c "$shim" -o "$obj_shim"

tmp_out="$tmp_dir/libfdm_qjs.a"
ar rcs "$tmp_out" "$obj_quickjs" "$obj_dtoa" "$obj_libregexp" "$obj_libunicode" "$obj_shim"
if command -v ranlib >/dev/null 2>&1; then
    ranlib "$tmp_out"
fi
mv "$tmp_out" "$out"

tmp_stamp="$tmp_dir/libfdm_qjs.source"
printf '%s\n' "$vendor" > "$tmp_stamp"
mv "$tmp_stamp" "$stamp"
