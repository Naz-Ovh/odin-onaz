// Self-extracting Linux `.run` installer builder: POSIX shell header
// (fixed-point byte offset + embedded SHA-256 check) concatenated with a
// gzipped tar payload. Bundles either a caller-supplied setup executable
// or a portable built-in POSIX installer supporting --user, --system,
// --dir, --uninstall, and --quiet.
package pack_linux

import "core:fmt"
import "core:os"
import "core:sort"
import "core:strings"
import pack "onaz:pack/core"

// build_run writes <out_dir>/<prefix>-<ver>-<build_id>-<arch>.run and
// upserts the "run" (plus parts) entry into <manifest_file>.
@(require_results)
build_run :: proc(info: pack.App_Info, files: []pack.File_Entry, opts: pack.Linux_Options, out_dir: string, allocator := context.allocator) -> (pack.Build_Result, pack.Error) {
	if !pack.validate_app_info(info) || len(out_dir) == 0 {
		return {}, .Bad_Input
	}
	arch := pack.effective_arch(opts)
	extras_buf := [3][]u8{info.icon_svg, info.icon_png, opts.setup_exe}
	extras := extras_buf[:3] if len(opts.setup_exe) > 0 else extras_buf[:2]
	build_id, berr := pack.compute_build_id(info.version, files, extras, allocator)
	if berr != .None {
		return {}, berr
	}
	ok := false
	defer if !ok {
		delete(build_id, allocator)
	}
	glibc, gerr := pack.glibc_floor_or_empty(files, context.temp_allocator)
	if gerr != .None {
		return {}, gerr
	}
	mtime := pack.effective_mtime(opts)
	display_ver := fmt.aprintf("%s-%s", info.version, build_id, allocator = allocator)
	if len(display_ver) == 0 {
		return {}, .Alloc_Failed
	}
	defer if !ok {
		delete(display_ver, allocator)
	}

	tar_bytes, terr := run_build_payload_tar(info, files, opts, display_ver, glibc, arch, mtime)
	if terr != .None {
		return {}, terr
	}
	defer delete(tar_bytes, context.temp_allocator)

	tgz_bytes, gzerr := pack.gzip_compress(tar_bytes, context.temp_allocator)
	if gzerr != .None {
		return {}, gzerr
	}
	defer delete(tgz_bytes, context.temp_allocator)

	tgz_sha, serr := pack.sha256_hex(tgz_bytes, context.temp_allocator)
	if serr != .None {
		return {}, serr
	}
	header_txt, _ := run_render_header(info, opts, display_ver, arch, tgz_sha, context.temp_allocator)

	full, ferr := make([]u8, len(header_txt) + len(tgz_bytes), context.temp_allocator)
	if ferr != nil || full == nil {
		return {}, .Alloc_Failed
	}
	copy(full, header_txt)
	copy(full[len(header_txt):], tgz_bytes)

	prefix := opts.file_prefix if len(opts.file_prefix) > 0 else info.id
	fname := fmt.aprintf("%s-%s-%s.run", prefix, display_ver, arch, allocator = allocator)
	if len(fname) == 0 {
		return {}, .Alloc_Failed
	}
	defer if !ok {
		delete(fname, allocator)
	}
	out_clean := strings.trim_right(out_dir, "/\\")
	path := fmt.aprintf("%s/%s", out_clean, fname, allocator = allocator)
	if len(path) == 0 {
		return {}, .Alloc_Failed
	}
	defer if !ok {
		delete(path, allocator)
	}

	written := false
	final_bytes := full
	if opts.keep_existing && os.exists(path) {
		existing, rerr := os.read_entire_file(path, context.temp_allocator)
		if rerr != nil {
			return {}, .Io_Failed
		}
		final_bytes = existing
	} else {
		if werr := pack.write_file_atomic(path, full, true); werr != .None {
			return {}, werr
		}
		written = true
	}

	sha, fserr := pack.sha256_hex(final_bytes, allocator)
	if fserr != .None {
		return {}, fserr
	}
	defer if !ok {
		delete(sha, allocator)
	}
	parts, perr := pack.collect_part_stats(files, context.temp_allocator)
	if perr != .None {
		return {}, perr
	}
	defer delete(parts)
	merr := pack.manifest_upsert(out_clean, opts.manifest_file, display_ver, glibc, arch, "run", pack.Artifact_Meta{
		file = fname,
		sha256 = sha,
		size = u64(len(final_bytes)),
	}, parts)
	if merr != .None {
		return {}, merr
	}
	ok = true
	return pack.Build_Result{
		path = path,
		file_name = fname,
		version = display_ver,
		build_id = build_id,
		sha256 = sha,
		size = u64(len(final_bytes)),
		written = written,
	}, .None
}

@(private = "file")
run_build_payload_tar :: proc(info: pack.App_Info, files: []pack.File_Entry, opts: pack.Linux_Options, version, glibc, arch: string, mtime: u64) -> ([]u8, pack.Error) {
	list, aerr := make([dynamic]pack.Tar_Entry, 0, len(files) + 12, context.temp_allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	seen := make(map[string]bool, 16, context.temp_allocator)
	add_parents := proc(list: ^[dynamic]pack.Tar_Entry, seen: ^map[string]bool, rel: string, mtime: u64) {
		for i in 0 ..< len(rel) {
			if rel[i] == '/' && i > 0 {
				sub := rel[:i]
				if sub not_in seen^ {
					seen[sub] = true
					append(list, pack.Tar_Entry{path = sub, kind = .Dir, mode = 0o755, mtime = mtime})
				}
			}
		}
	}
	for f in files {
		rel := strings.trim(f.rel_path, "/")
		add_parents(&list, &seen, rel, mtime)
		if len(f.symlink_target) > 0 {
			append(&list, pack.Tar_Entry{path = rel, kind = .Symlink, mode = 0o777, mtime = mtime, link_target = f.symlink_target})
		} else {
			mode := u32(0o755) if f.executable else u32(0o644)
			append(&list, pack.Tar_Entry{path = rel, kind = .File, mode = mode, mtime = mtime, data = f.data})
		}
	}
	if len(info.icon_svg) > 0 {
		icon_rel := fmt.tprintf("%s.svg", info.id)
		append(&list, pack.Tar_Entry{path = icon_rel, kind = .File, mode = 0o644, mtime = mtime, data = info.icon_svg})
	}
	if len(opts.desktop_entry_override) > 0 || len(opts.desktop_exec) > 0 {
		dtxt, derr := pack.render_desktop_entry(info, opts, context.temp_allocator)
		if derr != .None {
			return nil, derr
		}
		d_rel := fmt.tprintf("%s.desktop.in", info.id)
		append(&list, pack.Tar_Entry{path = d_rel, kind = .File, mode = 0o644, mtime = mtime, data = transmute([]u8)dtxt})
	}
	if len(opts.setup_exe) > 0 {
		sname := opts.setup_exe_name if len(opts.setup_exe_name) > 0 else "setup"
		append(&list, pack.Tar_Entry{path = sname, kind = .File, mode = 0o755, mtime = mtime, data = opts.setup_exe})
	}
	manifest_txt := run_inner_manifest(version, glibc, arch, files)
	append(&list, pack.Tar_Entry{path = "manifest.json", kind = .File, mode = 0o644, mtime = mtime, data = transmute([]u8)manifest_txt})
	sort.quick_sort_proc(list[:], proc(a, b: pack.Tar_Entry) -> int {
		return strings.compare(a.path, b.path)
	})
	return pack.tar_write(list[:], context.temp_allocator)
}

@(private = "file")
run_inner_manifest :: proc(version, glibc, arch: string, files: []pack.File_Entry) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "{\n")
	fmt.sbprintf(&b, "  \"version\": \"%s\",\n  \"glibc\": \"%s\",\n  \"arch\": \"%s\",\n", version, glibc, arch)
	strings.write_string(&b, "  \"files\": [\n")
	wrote := false
	for f in files {
		if len(f.part) == 0 || len(f.symlink_target) > 0 {
			continue
		}
		if wrote {
			strings.write_string(&b, ",\n")
		}
		hex, _ := pack.sha256_hex(f.data, context.temp_allocator)
		strings.write_string(&b, "    { ")
		fmt.sbprintf(&b, "\"path\": \"%s\", \"size\": %d, \"sha256\": \"%s\"", f.rel_path, len(f.data), hex)
		strings.write_string(&b, " }")
		wrote = true
	}
	strings.write_string(&b, "\n  ]\n}\n")
	return strings.to_string(b)
}

@(private = "file")
run_render_header :: proc(info: pack.App_Info, opts: pack.Linux_Options, version, arch, sha: string, allocator := context.temp_allocator) -> (string, int) {
	tmpl := RUN_BIN_TEMPLATE if len(opts.setup_exe) > 0 else RUN_SHELL_TEMPLATE
	sname := opts.setup_exe_name if len(opts.setup_exe_name) > 0 else "setup"
	prefix := opts.file_prefix if len(opts.file_prefix) > 0 else info.id
	link_pairs := build_link_pairs(opts.bin_links, context.temp_allocator)

	offset := 0
	for {
		s := tmpl
		s, _ = strings.replace_all(s, "@APP_NAME@", info.name, context.temp_allocator)
		s, _ = strings.replace_all(s, "@APP_ID@", info.id, context.temp_allocator)
		s, _ = strings.replace_all(s, "@VERSION@", version, context.temp_allocator)
		s, _ = strings.replace_all(s, "@ARCH@", arch, context.temp_allocator)
		s, _ = strings.replace_all(s, "@PREFIX@", prefix, context.temp_allocator)
		s, _ = strings.replace_all(s, "@SHA256@", sha, context.temp_allocator)
		s, _ = strings.replace_all(s, "@SETUP_EXE@", sname, context.temp_allocator)
		s, _ = strings.replace_all(s, "@BIN_LINKS@", link_pairs, context.temp_allocator)
		s, _ = strings.replace_all(s, "@QUIT_CMD@", opts.quit_command, context.temp_allocator)
		s, _ = strings.replace_all(s, "@POST_USER_CMD@", opts.post_install_user_cmd, context.temp_allocator)
		off_str := fmt.tprintf("%d", offset)
		s, _ = strings.replace_all(s, "@OFFSET@", off_str, context.temp_allocator)
		if len(s) == offset {
			out, _ := strings.clone(s, allocator)
			return out, offset
		}
		offset = len(s)
	}
}

@(private = "file")
build_link_pairs :: proc(links: []pack.Bin_Link, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for l, i in links {
		if len(l.name) == 0 || len(l.target_rel) == 0 {
			continue
		}
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		fmt.sbprintf(&b, "%s:%s", l.name, l.target_rel)
	}
	return strings.to_string(b)
}

@(private = "file")
RUN_BIN_TEMPLATE :: `#!/bin/sh
# @APP_NAME@ @VERSION@ self-extracting installer.
# Run as a file: sh @PREFIX@-@VERSION@-@ARCH@.run [--quiet]
set -eu

PAYLOAD_OFFSET=@OFFSET@
PAYLOAD_SHA256='@SHA256@'

die() { printf '%s: %s\n' "@APP_ID@" "$1" >&2; exit 1; }
command -v gzip >/dev/null 2>&1 || die "gzip is required"
command -v tar >/dev/null 2>&1 || die "tar is required"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/@APP_ID@-setup.XXXXXX") || die "cannot create temp folder"
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

tail -c +$((PAYLOAD_OFFSET + 1)) "$0" > "$tmp/payload.tgz" || die "cannot read payload"
if command -v sha256sum >/dev/null 2>&1; then
    printf '%s  %s\n' "$PAYLOAD_SHA256" "$tmp/payload.tgz" | sha256sum -c - >/dev/null 2>&1 || die "checksum mismatch"
fi

gzip -dc "$tmp/payload.tgz" | tar -xf - -C "$tmp" || die "cannot unpack payload"
[ -x "$tmp/@SETUP_EXE@" ] || die "unpacked installer missing @SETUP_EXE@"

if [ -z "${WAYLAND_DISPLAY:-}" ]; then
    set -- --quiet "$@"
fi
status=0
"$tmp/@SETUP_EXE@" "$@" || status=$?
exit "$status"
`

@(private = "file")
RUN_SHELL_TEMPLATE :: `#!/bin/sh
# @APP_NAME@ @VERSION@ self-extracting installer.
# Usage: sh @PREFIX@-@VERSION@-@ARCH@.run [--user|--system] [--dir PATH] [--uninstall] [--quiet]
set -eu

PAYLOAD_OFFSET=@OFFSET@
PAYLOAD_SHA256='@SHA256@'
APP_NAME='@APP_NAME@'
APP_ID='@APP_ID@'
BIN_LINKS='@BIN_LINKS@'
QUIT_CMD='@QUIT_CMD@'
POST_USER_CMD='@POST_USER_CMD@'

SCOPE="user"
CUSTOM_DIR=""
UNINSTALL=0
QUIET=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --user) SCOPE="user"; shift ;;
        --system) SCOPE="system"; shift ;;
        --scope) SCOPE=$2; shift 2 ;;
        --scope=*) SCOPE=${1#--scope=}; shift ;;
        --dir) CUSTOM_DIR=$2; shift 2 ;;
        --dir=*) CUSTOM_DIR=${1#--dir=}; shift ;;
        --uninstall) UNINSTALL=1; shift ;;
        --quiet) QUIET=1; shift ;;
        *) shift ;;
    esac
done

say() { [ "$QUIET" -eq 1 ] || printf '%s\n' "$*"; }
die() { printf '%s: %s\n' "$APP_ID" "$1" >&2; exit 1; }
command -v gzip >/dev/null 2>&1 || die "gzip is required"
command -v tar >/dev/null 2>&1 || die "tar is required"

if [ "$SCOPE" = "system" ]; then
    INST_DIR=${CUSTOM_DIR:-"/opt/$APP_ID"}
    BIN_DIR="/usr/local/bin"
    APP_DIR="/usr/share/applications"
    ICON_DIR="/usr/share/icons/hicolor/scalable/apps"
    if [ "$(id -u)" -ne 0 ]; then
        if command -v sudo >/dev/null 2>&1; then
            args="--system --dir $INST_DIR"
            [ "$UNINSTALL" -eq 1 ] && args="$args --uninstall"
            [ "$QUIET" -eq 1 ] && args="$args --quiet"
            exec sudo sh "$0" $args
        fi
        die "administrator privileges required for --system"
    fi
else
    HOME_DIR=${HOME:?HOME must be set}
    INST_DIR=${CUSTOM_DIR:-"$HOME_DIR/.local/opt/$APP_ID"}
    BIN_DIR="$HOME_DIR/.local/bin"
    APP_DIR="${XDG_DATA_HOME:-$HOME_DIR/.local/share}/applications"
    ICON_DIR="${XDG_DATA_HOME:-$HOME_DIR/.local/share}/icons/hicolor/scalable/apps"
fi

if [ "$UNINSTALL" -eq 1 ]; then
    [ -z "$QUIT_CMD" ] || sh -c "$QUIT_CMD" >/dev/null 2>&1 || true
    for pair in $BIN_LINKS; do
        name=${pair%%:*}
        rm -f "$BIN_DIR/$name"
    done
    rm -f "$APP_DIR/$APP_ID.desktop" "$ICON_DIR/$APP_ID.svg"
    rm -rf "$INST_DIR"
    say "Removed $APP_NAME from $INST_DIR"
    exit 0
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/$APP_ID-setup.XXXXXX") || die "cannot create temp folder"
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

tail -c +$((PAYLOAD_OFFSET + 1)) "$0" > "$tmp/payload.tgz" || die "cannot read payload"
if command -v sha256sum >/dev/null 2>&1; then
    printf '%s  %s\n' "$PAYLOAD_SHA256" "$tmp/payload.tgz" | sha256sum -c - >/dev/null 2>&1 || die "checksum mismatch"
fi

mkdir -p "$tmp/unpack"
gzip -dc "$tmp/payload.tgz" | tar -xf - -C "$tmp/unpack" || die "cannot unpack payload"
[ -z "$QUIT_CMD" ] || sh -c "$QUIT_CMD" >/dev/null 2>&1 || true

rm -rf "$INST_DIR"
mkdir -p "$INST_DIR" "$BIN_DIR" "$APP_DIR" "$ICON_DIR"
cp -R "$tmp/unpack/"* "$INST_DIR/"
rm -f "$INST_DIR/manifest.json" "$INST_DIR/$APP_ID.desktop.in"

for pair in $BIN_LINKS; do
    name=${pair%%:*}
    rel=${pair#*:}
    ln -sf "$INST_DIR/$rel" "$BIN_DIR/$name"
done

if [ -f "$INST_DIR/$APP_ID.svg" ]; then
    cp -f "$INST_DIR/$APP_ID.svg" "$ICON_DIR/$APP_ID.svg"
fi
if [ -f "$tmp/unpack/$APP_ID.desktop.in" ]; then
    orig_exec=$(awk -F= '/^Exec=/{print $2; exit}' "$tmp/unpack/$APP_ID.desktop.in")
    exec_base=${orig_exec##*/}
    exec_name=${exec_base%% *}
    exec_bin="$BIN_DIR/$exec_name"
    [ -e "$exec_bin" ] || exec_bin="$INST_DIR/$exec_name"
    sed "s|^Exec=.*|Exec=$exec_bin|" "$tmp/unpack/$APP_ID.desktop.in" > "$APP_DIR/$APP_ID.desktop"
fi

if [ "$(id -u)" -ne 0 ] && [ -n "$POST_USER_CMD" ]; then
    sh -c "$POST_USER_CMD" >/dev/null 2>&1 || true
fi

say "Installed $APP_NAME @VERSION@ into $INST_DIR"
exit 0
`
