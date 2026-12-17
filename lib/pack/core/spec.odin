// Core packaging configuration types, result handles, and shared
// validation helpers for onaz:pack. Zero application-specific
// defaults live here: callers pass metadata, files, and options.
package pack_core

DEFAULT_MTIME :: u64(1_700_000_000)

// Error reports why packaging, compression, or serialization failed.
Error :: enum u8 {
	None = 0,
	Bad_Input,
	Alloc_Failed,
	Io_Failed,
	Compress_Failed,
	Tool_Missing,
	Format_Overflow,
	No_Glibc_Symbol,
}

// App_Info describes the product being packaged. Zero-valued optional
// strings fall back to safe defaults per target format.
App_Info :: struct {
	name:        string,
	id:          string,
	version:     string,
	release:     u32,
	summary:     string,
	description: string,
	publisher:   string,
	maintainer:  string,
	license:     string,
	homepage:    string,
	section:     string,
	group:       string,
	categories:  []string,
	keywords:    []string,
	wm_class:    string,
	generic_name: string,
	icon_svg:    []u8,
	icon_png:    []u8,
	icon_ico:    []u8,
}

// File_Entry is one caller-supplied file or symlink in the payload.
// data is borrowed until the build proc returns.
File_Entry :: struct {
	rel_path:       string,
	data:           []u8,
	part:           string,
	executable:     bool,
	symlink_target: string,
}

// Bin_Link creates a symlink <bin_dir>/<name> -> <relative lib>/<target_rel>.
Bin_Link :: struct {
	name:       string,
	target_rel: string,
}

// Tree_Entry is one materialized filesystem node relative to root (/).
Tree_Entry :: struct {
	path:      string,
	mode:      u32,
	data:      []u8,
	owns_data: bool,
	symlink:   string,
	is_dir:    bool,
}

// Linux_Options configures how Linux packages and installers are built.
Linux_Options :: struct {
	arch:                         string,
	lib_dir:                      string,
	bin_dir:                      string,
	bin_links:                    []Bin_Link,
	desktop_exec:                 string,
	desktop_entry_override:       string,
	deb_depends:                  []string,
	rpm_requires:                 []string,
	pacman_depends:               []string,
	quit_command:                 string,
	post_install_user_cmd:        string,
	download_base_url:            string,
	download_version_url_template: string,
	manifest_file:                string,
	file_prefix:                  string,
	setup_exe:                    []u8,
	setup_exe_name:               string,
	appimage_runtime:             []u8,
	mtime:                        u64,
	keep_existing:                bool,
}

// Build_Result describes one produced package file on disk.
Build_Result :: struct {
	path:      string,
	file_name: string,
	version:   string,
	build_id:  string,
	sha256:    string,
	size:      u64,
	written:   bool,
}

// tree_destroy frees all owned strings and buffers inside entries and
// deletes the entries slice itself.
tree_destroy :: proc(entries: []Tree_Entry, allocator := context.allocator) {
	if entries == nil {
		return
	}
	for e in entries {
		if len(e.path) > 0 {
			delete(e.path, allocator)
		}
		if len(e.symlink) > 0 {
			delete(e.symlink, allocator)
		}
		if e.owns_data && e.data != nil {
			delete(e.data, allocator)
		}
	}
	delete(entries, allocator)
}

// build_result_destroy frees owned strings inside a Build_Result.
build_result_destroy :: proc(r: ^Build_Result, allocator := context.allocator) {
	if r == nil {
		return
	}
	if len(r.path) > 0 {
		delete(r.path, allocator)
	}
	if len(r.file_name) > 0 {
		delete(r.file_name, allocator)
	}
	if len(r.version) > 0 {
		delete(r.version, allocator)
	}
	if len(r.build_id) > 0 {
		delete(r.build_id, allocator)
	}
	if len(r.sha256) > 0 {
		delete(r.sha256, allocator)
	}
	r^ = {}
}

// effective_release returns info.release when > 0, else 1.
@(require_results)
effective_release :: proc(info: App_Info) -> u32 {
	if info.release > 0 {
		return info.release
	}
	return 1
}

// effective_arch returns opts.arch when set, else "x86_64".
@(require_results)
effective_arch :: proc(opts: Linux_Options) -> string {
	if len(opts.arch) > 0 {
		return opts.arch
	}
	return "x86_64"
}

// effective_mtime returns opts.mtime when non-zero, else DEFAULT_MTIME.
@(require_results)
effective_mtime :: proc(opts: Linux_Options) -> u64 {
	if opts.mtime > 0 {
		return opts.mtime
	}
	return DEFAULT_MTIME
}

// validate_app_info checks mandatory identity fields (id, name, version).
@(require_results)
validate_app_info :: proc(info: App_Info) -> bool {
	if len(info.id) == 0 || len(info.name) == 0 || len(info.version) == 0 {
		return false
	}
	for i in 0 ..< len(info.id) {
		c := info.id[i]
		valid := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '.' || c == '+'
		if !valid {
			return false
		}
	}
	return true
}
