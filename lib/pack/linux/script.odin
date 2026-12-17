// Generates configurable POSIX shell online installer (`install.sh`)
// from Script_Options (caller's app name, package id, download base URL,
// version URL template, quit command, and post-install hook). Zero
// hardcoded app or repo URLs.
package pack_linux

import "core:fmt"
import "core:strings"
import pack "onaz:pack/core"

Script_Options :: struct {
	app_name:                     string,
	pkg_id:                       string,
	default_base_url:             string,
	version_url_template:         string,
	manifest_file:                string,
	quit_command:                 string,
	post_install_user_cmd:        string,
	script_file_name:             string,
}

// render_install_script builds a standalone POSIX `sh` installer script.
@(require_results)
render_install_script :: proc(sopts: Script_Options, allocator := context.allocator) -> (string, pack.Error) {
	if len(sopts.app_name) == 0 || len(sopts.pkg_id) == 0 || len(sopts.default_base_url) == 0 {
		return "", .Bad_Input
	}
	manifest := sopts.manifest_file if len(sopts.manifest_file) > 0 else "linux-manifest.json"
	ver_tpl := sopts.version_url_template if len(sopts.version_url_template) > 0 else strings.trim_right(sopts.default_base_url, "/")
	out := SCRIPT_TEMPLATE
	out, _ = strings.replace_all(out, "@APP_NAME@", sopts.app_name, context.temp_allocator)
	out, _ = strings.replace_all(out, "@PKG_ID@", sopts.pkg_id, context.temp_allocator)
	out, _ = strings.replace_all(out, "@DEFAULT_BASE_URL@", strings.trim_right(sopts.default_base_url, "/"), context.temp_allocator)
	out, _ = strings.replace_all(out, "@VERSION_URL_TEMPLATE@", strings.trim_right(ver_tpl, "/"), context.temp_allocator)
	out, _ = strings.replace_all(out, "@MANIFEST_FILE@", manifest, context.temp_allocator)
	out, _ = strings.replace_all(out, "@QUIT_CMD@", sopts.quit_command, context.temp_allocator)
	out, _ = strings.replace_all(out, "@POST_USER_CMD@", sopts.post_install_user_cmd, context.temp_allocator)
	cloned, cerr := strings.clone(out, allocator)
	if cerr != nil {
		return "", .Alloc_Failed
	}
	return cloned, .None
}

// write_install_script renders and writes <out_dir>/<file_name> with 0755 permissions.
@(require_results)
write_install_script :: proc(sopts: Script_Options, out_dir: string, file_name := "install.sh", allocator := context.allocator) -> (string, pack.Error) {
	fname := sopts.script_file_name if len(sopts.script_file_name) > 0 else file_name
	if len(out_dir) == 0 || len(fname) == 0 {
		return "", .Bad_Input
	}
	txt, rerr := render_install_script(sopts, context.temp_allocator)
	if rerr != .None {
		return "", rerr
	}
	path := fmt.aprintf("%s/%s", strings.trim_right(out_dir, "/\\"), fname, allocator = allocator)
	if len(path) == 0 {
		return "", .Alloc_Failed
	}
	if werr := pack.write_file_atomic(path, transmute([]u8)txt, true); werr != .None {
		delete(path, allocator)
		return "", werr
	}
	return path, .None
}

@(private = "file")
SCRIPT_TEMPLATE :: `#!/bin/sh
# @APP_NAME@ for Linux (configurable online installer).
set -eu

APP_NAME='@APP_NAME@'
PKG_ID='@PKG_ID@'
DEFAULT_BASE_URL='@DEFAULT_BASE_URL@'
VERSION_URL_TEMPLATE='@VERSION_URL_TEMPLATE@'
MANIFEST_FILE='@MANIFEST_FILE@'
QUIT_CMD='@QUIT_CMD@'
POST_USER_CMD='@POST_USER_CMD@'

RELEASE_BASE=""
VERSION=""
SCOPE="user"
METHOD="auto"
DIR=""
UNINSTALL=0
YES=0

usage() {
    cat <<EOF
$APP_NAME — Linux installer

usage:
  install.sh [options]

options:
  -v, --version <ver>       Install a specific version
      --user                Install for current user (default)
      --system              Install system-wide (OS package if supported, else /opt)
      --scope <user|system> Same as --user / --system
      --method <auto|native|standalone>
                            Package format for --system (default: auto)
      --dir <path>          Custom install folder (standalone installs)
      --uninstall           Remove $APP_NAME
  -y, --yes                 Do not prompt for confirmation
      --release-base <url>  Override release download base URL
  -h, --help                Show this help and exit
EOF
}

say() { printf '%s\n' "$*"; }
die() { printf '%s: %s\n' "$PKG_ID" "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1; }

while [ "$#" -gt 0 ]; do
    case "$1" in
        -v|--version) [ "$#" -ge 2 ] || die "$1 needs a value"; VERSION=${2#v}; shift 2 ;;
        --version=*) VERSION=${1#--version=}; VERSION=${VERSION#v}; shift ;;
        --user) SCOPE="user"; shift ;;
        --system) SCOPE="system"; shift ;;
        --scope) [ "$#" -ge 2 ] || die "--scope needs a value"; SCOPE=$2; shift 2 ;;
        --scope=*) SCOPE=${1#--scope=}; shift ;;
        --method) [ "$#" -ge 2 ] || die "--method needs a value"; METHOD=$2; shift 2 ;;
        --method=*) METHOD=${1#--method=}; shift ;;
        --dir) [ "$#" -ge 2 ] || die "--dir needs a value"; DIR=$2; shift 2 ;;
        --dir=*) DIR=${1#--dir=}; shift ;;
        --uninstall) UNINSTALL=1; shift ;;
        -y|--yes) YES=1; shift ;;
        --release-base) [ "$#" -ge 2 ] || die "--release-base needs a value"; RELEASE_BASE=$2; shift 2 ;;
        --release-base=*) RELEASE_BASE=${1#--release-base=}; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1 (try --help)" ;;
    esac
done

case "$SCOPE" in
    user) ;;
    system|machine) SCOPE="system" ;;
    *) die "unknown scope '$SCOPE'" ;;
esac
case "$METHOD" in
    auto|native|standalone) ;;
    *) die "unknown method '$METHOD'" ;;
esac

run_root() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    elif need sudo; then
        sudo "$@"
    elif need pkexec; then
        pkexec "$@"
    else
        die "administrator privileges required (install sudo or pkexec, or run as root)"
    fi
}

detect_native_pkg() {
    ids=""
    if [ -r /etc/os-release ]; then
        ids=$(awk -F= '/^(ID|ID_LIKE)=/ { gsub(/"/, "", $2); printf "%s ", tolower($2) }' /etc/os-release)
    fi
    for id in $ids; do
        case "$id" in
            debian|ubuntu|linuxmint|pop|elementary|zorin|kali|neon)
                if need dpkg && need apt-get; then printf 'deb'; return 0; fi ;;
            arch|cachyos|endeavouros|manjaro|garuda|artix)
                if need pacman; then printf 'pacman'; return 0; fi ;;
            fedora|rhel|centos|rocky|almalinux|opensuse*|suse)
                if need rpm && (need dnf || need zypper); then printf 'rpm'; return 0; fi ;;
        esac
    done
    return 1
}

fetch() {
    if need curl; then
        curl -fsSL --retry 2 --connect-timeout 15 -o "$2" "$1"
    elif need wget; then
        wget -q -O "$2" "$1"
    else
        die "curl or wget is required"
    fi
}

verify_sha256() {
    [ -n "$2" ] || return 0
    if need sha256sum; then
        printf '%s  %s\n' "$2" "$1" | sha256sum -c - >/dev/null 2>&1 || die "checksum mismatch"
    elif need shasum; then
        printf '%s  %s\n' "$2" "$1" | shasum -a 256 -c - >/dev/null 2>&1 || die "checksum mismatch"
    else
        say "warning: no sha256sum/shasum found, skipping verification"
    fi
}

json_top() {
    awk -v k="$2" '
        $0 ~ "^  \"" k "\":" {
            if (match($0, "\"[^\"]*\"[[:space:]]*,?[[:space:]]*$")) {
                v = substr($0, RSTART + 1, RLENGTH)
                sub(/".*/, "", v)
                print v
                exit
            }
        }
    ' "$1"
}

json_artifact() {
    awk -v sec="$2" -v k="$3" '
        /^  "artifacts":/ { in_art = 1; next }
        in_art && /^  \}/ { exit }
        in_art && $0 ~ "^    \"" sec "\":" { in_sec = 1; next }
        in_sec && /^    \}/ { in_sec = 0; next }
        in_sec && $0 ~ "^      \"" k "\":" {
            line = $0
            sub("^      \"" k "\":[[:space:]]*", "", line)
            sub(/,[[:space:]]*$/, "", line)
            gsub(/^"|"$/, "", line)
            print line
            exit
        }
    ' "$1"
}

glibc_ok() {
    awk -v want="$1" -v have="$2" 'BEGIN {
        if (want == "") exit 0
        split(want, w, ".")
        split(have, h, ".")
        for (i = 1; i <= 2; i++) {
            if ((h[i] + 0) < (w[i] + 0)) exit 1
            if ((h[i] + 0) > (w[i] + 0)) exit 0
        }
        exit 0
    }'
}

if [ -n "$RELEASE_BASE" ]; then
    BASE=${RELEASE_BASE%/}
elif [ -n "$VERSION" ]; then
    BASE=$(printf '%s' "$VERSION_URL_TEMPLATE" | sed "s|@VERSION@|$VERSION|g")
else
    BASE=$DEFAULT_BASE_URL
fi

if [ "$UNINSTALL" -eq 1 ] && [ "$SCOPE" = "system" ]; then
    if need dpkg && dpkg -s "$PKG_ID" >/dev/null 2>&1; then
        run_root apt-get remove -y "$PKG_ID"; exit 0
    elif need pacman && pacman -Q "$PKG_ID" >/dev/null 2>&1; then
        run_root pacman -R --noconfirm "$PKG_ID"; exit 0
    elif need rpm && rpm -q "$PKG_ID" >/dev/null 2>&1; then
        if need dnf; then run_root dnf remove -y "$PKG_ID"; else run_root rpm -e "$PKG_ID"; fi
        exit 0
    fi
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/$PKG_ID-inst.XXXXXX") || die "cannot create temp folder"
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

say "$APP_NAME: fetching release metadata..."
fetch "$BASE/$MANIFEST_FILE" "$tmp/$MANIFEST_FILE" || die "cannot fetch $BASE/$MANIFEST_FILE"

rel_version=$(json_top "$tmp/$MANIFEST_FILE" "version")
wanted_glibc=$(json_top "$tmp/$MANIFEST_FILE" "glibc")
[ -n "$rel_version" ] || die "incomplete manifest"

if [ -n "$wanted_glibc" ]; then
    glibc=$(getconf GNU_LIBC_VERSION 2>/dev/null | awk 'NF == 2 { print $2 }') || true
    [ -n "${glibc:-}" ] || die "$APP_NAME requires glibc $wanted_glibc+"
    glibc_ok "$wanted_glibc" "$glibc" || die "requires glibc $wanted_glibc+ (found $glibc)"
fi

use_native=""
if [ "$UNINSTALL" -eq 0 ] && [ "$SCOPE" = "system" ] && [ "$METHOD" != "standalone" ] && [ -z "$DIR" ]; then
    native=$(detect_native_pkg || true)
    if [ -n "$native" ]; then
        pkg_file=$(json_artifact "$tmp/$MANIFEST_FILE" "$native" "file")
        [ -n "$pkg_file" ] && use_native=$native
    fi
    [ "$METHOD" != "native" ] || [ -n "$use_native" ] || die "no native package for this distro"
fi

if [ -n "$use_native" ]; then
    pkg_file=$(json_artifact "$tmp/$MANIFEST_FILE" "$use_native" "file")
    pkg_sha=$(json_artifact "$tmp/$MANIFEST_FILE" "$use_native" "sha256")
    say "Downloading $APP_NAME $rel_version ($use_native)..."
    chmod 0755 "$tmp"
    fetch "$BASE/$pkg_file" "$tmp/$pkg_file" || die "download failed"
    verify_sha256 "$tmp/$pkg_file" "$pkg_sha"
    chmod 0644 "$tmp/$pkg_file"
    [ -z "$QUIT_CMD" ] || sh -c "$QUIT_CMD" >/dev/null 2>&1 || true
    case "$use_native" in
        deb) run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --allow-downgrades "$tmp/$pkg_file" ;;
        pacman) run_root pacman -U --noconfirm "$tmp/$pkg_file" ;;
        rpm)
            if need dnf; then run_root dnf install -y "$tmp/$pkg_file"
            elif need zypper; then run_root zypper --non-interactive install --allow-unsigned-rpm "$tmp/$pkg_file"
            else run_root rpm -Uvh --replacepkgs "$tmp/$pkg_file"; fi ;;
    esac
    if [ "$(id -u)" -ne 0 ] && [ -n "$POST_USER_CMD" ]; then
        sh -c "$POST_USER_CMD" >/dev/null 2>&1 || true
    fi
    say "Installed $APP_NAME $rel_version ($use_native)"
    exit 0
fi

run_file=$(json_artifact "$tmp/$MANIFEST_FILE" "run" "file")
run_sha=$(json_artifact "$tmp/$MANIFEST_FILE" "run" "sha256")
[ -n "$run_file" ] || die "manifest missing standalone .run installer"
say "Downloading $APP_NAME $rel_version..."
fetch "$BASE/$run_file" "$tmp/$run_file" || die "download failed"
verify_sha256 "$tmp/$run_file" "$run_sha"

set -- --quiet --scope "$SCOPE"
[ -z "$DIR" ] || set -- "$@" --dir "$DIR"
[ "$UNINSTALL" -eq 0 ] || set -- "$@" --uninstall
: "$YES"
sh "$tmp/$run_file" "$@"
`
