// Compose-style YAML loader for onaz:pack: parses a `.yml`/`.yaml` file
// via onaz:encoding/yaml into a pack.Config ready for run_linux / run_windows /
// run_bash / run_pwsh. Call loaded_config_destroy(&lc) when done.
package pack

import "base:runtime"
import vmem "core:mem/virtual"
import "core:os"
import "core:strings"
import yaml "onaz:encoding/yaml"

Loaded_Config :: struct {
	config:    Config,
	doc:       yaml.Document,
	arena:     ^vmem.Arena,
	allocator: runtime.Allocator,
}

// loaded_config_destroy frees all YAML DOM nodes and slices allocated for lc.
loaded_config_destroy :: proc(lc: ^Loaded_Config) {
	if lc == nil {
		return
	}
	yaml.document_destroy(&lc.doc)
	if lc.arena != nil {
		vmem.arena_destroy(lc.arena)
		free(lc.arena, lc.allocator)
	}
	lc^ = {}
}

// load_yaml_file reads path from disk and decodes a compose-style pack.Config.
@(require_results)
load_yaml_file :: proc(path: string, allocator := context.allocator) -> (lc: Loaded_Config, err: Error) {
	if len(path) == 0 {
		return {}, .Bad_Input
	}
	data, rerr := os.read_entire_file(path, allocator)
	if rerr != nil {
		return {}, .Io_Failed
	}
	defer delete(data, allocator)
	return load_yaml_bytes(data, allocator)
}

// load_yaml_bytes decodes YAML bytes into a compose-style pack.Config.
@(require_results)
load_yaml_bytes :: proc(data: []u8, allocator := context.allocator) -> (lc: Loaded_Config, err: Error) {
	arena, perr := new(vmem.Arena, allocator)
	if perr != nil || arena == nil {
		return {}, .Alloc_Failed
	}
	lc.arena = arena
	lc.allocator = allocator
	ok := false
	defer if !ok {
		loaded_config_destroy(&lc)
	}
	if aerr := vmem.arena_init_growing(arena); aerr != nil {
		return {}, .Alloc_Failed
	}
	alloc := vmem.arena_allocator(arena)

	src_copy, cerr := strings.clone(string(data), alloc)
	if cerr != nil {
		return {}, .Alloc_Failed
	}
	doc, yerr := yaml.parse(src_copy, yaml.OPTS_DEFAULT, allocator)
	lc.doc = doc
	if yerr.code != .None {
		return {}, .Bad_Input
	}
	if !yaml.resolve_aliases(&lc.doc, alloc) {
		return {}, .Bad_Input
	}
	if lc.doc.root == nil || lc.doc.root.kind != .Map {
		return {}, .Bad_Input
	}

	r := lc.doc.root
	d := &lc.doc
	cfg := Config{}
	cfg.name = ystr(d, r, "name", alloc)
	cfg.id = ystr(d, r, "id", alloc)
	cfg.version = ystr(d, r, "version", alloc)
	cfg.version_file = ystr(d, r, "version_file", alloc)
	if rel, rok := yint(d, r, "release"); rok && rel > 0 {
		cfg.release = u32(rel)
	}
	cfg.summary = ystr(d, r, "summary", alloc)
	cfg.description = ystr(d, r, "description", alloc)
	cfg.author = ystr(d, r, "author", alloc)
	cfg.maintainer = ystr(d, r, "maintainer", alloc)
	cfg.license = ystr(d, r, "license", alloc)
	cfg.homepage = ystr(d, r, "homepage", alloc)
	cfg.section = ystr(d, r, "section", alloc)
	cfg.group = ystr(d, r, "group", alloc)
	cfg.generic_name = ystr(d, r, "generic_name", alloc)
	cfg.categories = ystr_list(d, r, "categories", alloc)
	cfg.keywords = ystr_list(d, r, "keywords", alloc)
	cfg.wm_class = ystr(d, r, "wm_class", alloc)
	cfg.out_dir = ystr(d, r, "out_dir", alloc)
	cfg.verbose = ybool(d, r, "verbose")
	if mt, mok := yint(d, r, "mtime"); mok && mt > 0 {
		cfg.mtime = u64(mt)
	}

	if ic := yaml.map_get(d, r, "icons"); ic != nil && ic.kind == .Map {
		cfg.icons = Icon_Files{
			svg_path = ystr(d, ic, "svg", alloc),
			png_path = ystr(d, ic, "png", alloc),
			ico_path = ystr(d, ic, "ico", alloc),
		}
	}
	cfg.additional_files = ysource_files(d, r, "additional_files", alloc)
	cfg.additional_dirs = ysource_dirs(d, r, "additional_dirs", alloc)

	if ln := yaml.map_get(d, r, "linux"); ln != nil && ln.kind == .Map {
		lcfg, lerr := parse_linux_yaml(d, ln, alloc)
		if lerr != .None {
			return {}, lerr
		}
		cfg.linux = lcfg
	}
	if wn := yaml.map_get(d, r, "windows"); wn != nil && wn.kind == .Map {
		cfg.windows = parse_windows_yaml(d, wn, alloc)
	}
	if sn := yaml.map_get(d, r, "script"); sn != nil && sn.kind == .Map {
		if bn := yaml.map_get(d, sn, "bash"); bn != nil && bn.kind == .Map {
			cfg.script.bash = Bash_Script_Config{
				out_dir              = ystr(d, bn, "out_dir", alloc),
				file_name            = ystr(d, bn, "file_name", alloc),
				download_base_url    = ystr(d, bn, "download_base_url", alloc),
				version_url_template = ystr(d, bn, "version_url_template", alloc),
				manifest_file        = ystr(d, bn, "manifest_file", alloc),
				quit_command         = ystr(d, bn, "quit_command", alloc),
				post_install_cmd     = ystr(d, bn, "post_install_cmd", alloc),
			}
		}
		if pn := yaml.map_get(d, sn, "pwsh"); pn != nil && pn.kind == .Map {
			cfg.script.pwsh = Pwsh_Script_Config{
				out_dir              = ystr(d, pn, "out_dir", alloc),
				file_name            = ystr(d, pn, "file_name", alloc),
				download_base_url    = ystr(d, pn, "download_base_url", alloc),
				version_url_template = ystr(d, pn, "version_url_template", alloc),
				manifest_file        = ystr(d, pn, "manifest_file", alloc),
				upgrade_code         = ystr(d, pn, "upgrade_code", alloc),
			}
		}
	}

	lc.config = cfg
	ok = true
	return lc, .None
}

@(private = "file", require_results)
parse_linux_yaml :: proc(d: ^yaml.Document, n: ^yaml.Node, alloc: runtime.Allocator) -> (Linux_Config, Error) {
	c := Linux_Config{
		out_dir               = ystr(d, n, "out_dir", alloc),
		arch                  = ystr(d, n, "arch", alloc),
		bin_dir               = ystr(d, n, "bin_dir", alloc),
		binaries              = ysource_files(d, n, "binaries", alloc),
		extra_files           = ysource_files(d, n, "extra_files", alloc),
		extra_dirs            = ysource_dirs(d, n, "extra_dirs", alloc),
		lib_dir               = ystr(d, n, "lib_dir", alloc),
		bin_link_dir          = ystr(d, n, "bin_link_dir", alloc),
		desktop_exec          = ystr(d, n, "desktop_exec", alloc),
		desktop_override      = ystr(d, n, "desktop_override", alloc),
		deb_depends           = ystr_list(d, n, "deb_depends", alloc),
		rpm_requires          = ystr_list(d, n, "rpm_requires", alloc),
		pacman_depends        = ystr_list(d, n, "pacman_depends", alloc),
		quit_command          = ystr(d, n, "quit_command", alloc),
		post_install_cmd      = ystr(d, n, "post_install_cmd", alloc),
		setup_exe_path        = ystr(d, n, "setup_exe_path", alloc),
		setup_exe_name        = ystr(d, n, "setup_exe_name", alloc),
		appimage_runtime_path = ystr(d, n, "appimage_runtime_path", alloc),
		manifest_file         = ystr(d, n, "manifest_file", alloc),
		file_prefix           = ystr(d, n, "file_prefix", alloc),
		keep_existing         = ybool(d, n, "keep_existing"),
	}
	if fn := yaml.map_get(d, n, "formats"); fn != nil && fn.kind == .Seq {
		fmts := make([dynamic]Linux_Format, 0, len(fn.seq), alloc)
		for item in fn.seq {
			if item == nil || item.kind != .Scalar {
				return {}, .Bad_Input
			}
			s, ok := yaml.scalar_string(d, item, alloc)
			if !ok {
				return {}, .Bad_Input
			}
			f, fok := parse_linux_fmt_name(s)
			if !fok {
				return {}, .Bad_Input
			}
			append(&fmts, f)
		}
		c.formats = fmts[:]
	}
	if ln := yaml.map_get(d, n, "bin_links"); ln != nil && ln.kind == .Seq {
		links := make([dynamic]Bin_Link, 0, len(ln.seq), alloc)
		for item in ln.seq {
			if item != nil && item.kind == .Map {
				append(&links, Bin_Link{
					name       = ystr(d, item, "name", alloc),
					target_rel = ystr(d, item, "target_rel", alloc),
				})
			}
		}
		c.bin_links = links[:]
	}
	return c, .None
}

@(private = "file")
parse_windows_yaml :: proc(d: ^yaml.Document, n: ^yaml.Node, alloc: runtime.Allocator) -> Windows_Config {
	c := Windows_Config{
		out_dir                = ystr(d, n, "out_dir", alloc),
		bin_dir                = ystr(d, n, "bin_dir", alloc),
		binaries               = ysource_files(d, n, "binaries", alloc),
		extra_files            = ysource_files(d, n, "extra_files", alloc),
		extra_dirs             = ysource_dirs(d, n, "extra_dirs", alloc),
		upgrade_code           = ystr(d, n, "upgrade_code", alloc),
		folder_short           = ystr(d, n, "folder_short", alloc),
		own_reg_key            = ystr(d, n, "own_reg_key", alloc),
		file_prefix            = ystr(d, n, "file_prefix", alloc),
		cabinet_name           = ystr(d, n, "cabinet_name", alloc),
		app_exe_rel            = ystr(d, n, "app_exe_rel", alloc),
		path_feature           = ystr(d, n, "path_feature", alloc),
		create_shortcuts       = ybool(d, n, "create_shortcuts"),
		shortcut_description   = ystr(d, n, "shortcut_description", alloc),
		quit_args              = ystr(d, n, "quit_args", alloc),
		uninstall_cleanup_args = ystr(d, n, "uninstall_cleanup_args", alloc),
		launch_silent_args     = ystr(d, n, "launch_silent_args", alloc),
		firewall_rule_name     = ystr(d, n, "firewall_rule_name", alloc),
		done_steps_heading     = ystr(d, n, "done_steps_heading", alloc),
		done_steps             = ystr_list(d, n, "done_steps", alloc),
		done_note              = ystr(d, n, "done_note", alloc),
		done_folder_rel        = ystr(d, n, "done_folder_rel", alloc),
		done_folder_button     = ystr(d, n, "done_folder_button", alloc),
		cli_only_hint          = ystr(d, n, "cli_only_hint", alloc),
		setup_ui_dll_path      = ystr(d, n, "setup_ui_dll_path", alloc),
		setup_ui_filename      = ystr(d, n, "setup_ui_filename", alloc),
		manifest_file          = ystr(d, n, "manifest_file", alloc),
		test_mode              = ybool(d, n, "test_mode"),
		keep_existing          = ybool(d, n, "keep_existing"),
		emit_pwsh_script       = ybool(d, n, "emit_pwsh_script"),
	}
	if fn := yaml.map_get(d, n, "features"); fn != nil && fn.kind == .Seq {
		list := make([dynamic]Feature_Spec, 0, len(fn.seq), alloc)
		for item in fn.seq {
			if item != nil && item.kind == .Map {
				append(&list, Feature_Spec{
					id            = ystr(d, item, "id", alloc),
					title         = ystr(d, item, "title", alloc),
					description   = ystr(d, item, "description", alloc),
					checkbox_prop = ystr(d, item, "checkbox_prop", alloc),
					default_on    = ybool(d, item, "default_on", true),
				})
			}
		}
		c.features = list[:]
	}
	if rn := yaml.map_get(d, n, "registry_entries"); rn != nil && rn.kind == .Seq {
		list := make([dynamic]Registry_Entry, 0, len(rn.seq), alloc)
		for item in rn.seq {
			if item != nil && item.kind == .Map {
				root := i32(-1)
				if rv, rok := yint(d, item, "root"); rok {
					root = i32(rv)
				}
				append(&list, Registry_Entry{
					root              = root,
					key               = ystr(d, item, "key", alloc),
					name              = ystr(d, item, "name", alloc),
					value             = ystr(d, item, "value", alloc),
					target_file_rel   = ystr(d, item, "target_file_rel", alloc),
					value_is_file_ref = ybool(d, item, "value_is_file_ref"),
					feature           = ystr(d, item, "feature", alloc),
				})
			}
		}
		c.registry_entries = list[:]
	}
	if pn := yaml.map_get(d, n, "extra_properties"); pn != nil && pn.kind == .Seq {
		list := make([dynamic]Property_KV, 0, len(pn.seq), alloc)
		for item in pn.seq {
			if item != nil && item.kind == .Map {
				append(&list, Property_KV{
					name  = ystr(d, item, "name", alloc),
					value = ystr(d, item, "value", alloc),
				})
			}
		}
		c.extra_properties = list[:]
	}
	return c
}

@(private = "file")
parse_linux_fmt_name :: proc(s: string) -> (Linux_Format, bool) {
	low := strings.to_lower(s, context.temp_allocator)
	switch low {
	case "deb":
		return .Deb, true
	case "rpm":
		return .Rpm, true
	case "pacman":
		return .Pacman, true
	case "tar":
		return .Tar, true
	case "run":
		return .Run, true
	case "appimage":
		return .AppImage, true
	case "bash", "script", "bash_script":
		return .Bash_Script, true
	}
	return .Deb, false
}

@(private = "file")
ystr :: proc(d: ^yaml.Document, m: ^yaml.Node, key: string, alloc: runtime.Allocator) -> string {
	n := yaml.map_get(d, m, key)
	if n == nil || n.kind != .Scalar {
		return ""
	}
	s, ok := yaml.scalar_string(d, n, alloc)
	return s if ok else ""
}

@(private = "file")
ybool :: proc(d: ^yaml.Document, m: ^yaml.Node, key: string, fallback := false) -> bool {
	b, ok := yaml.as_bool(d, yaml.map_get(d, m, key))
	return b if ok else fallback
}

@(private = "file")
yint :: proc(d: ^yaml.Document, m: ^yaml.Node, key: string) -> (i64, bool) {
	return yaml.as_int(d, yaml.map_get(d, m, key))
}

@(private = "file")
ystr_list :: proc(d: ^yaml.Document, m: ^yaml.Node, key: string, alloc: runtime.Allocator) -> []string {
	node := yaml.map_get(d, m, key)
	if node == nil || node.kind != .Seq {
		return nil
	}
	out := make([dynamic]string, 0, len(node.seq), alloc)
	for ch in node.seq {
		if ch != nil && ch.kind == .Scalar {
			if s, ok := yaml.scalar_string(d, ch, alloc); ok {
				append(&out, s)
			}
		}
	}
	return out[:]
}

@(private = "file")
ysource_files :: proc(d: ^yaml.Document, m: ^yaml.Node, key: string, alloc: runtime.Allocator) -> []Source_File {
	node := yaml.map_get(d, m, key)
	if node == nil || node.kind != .Seq {
		return nil
	}
	out := make([dynamic]Source_File, 0, len(node.seq), alloc)
	for ch in node.seq {
		if ch != nil && ch.kind == .Map {
			append(&out, Source_File{
				rel_path       = ystr(d, ch, "rel_path", alloc),
				src_path       = ystr(d, ch, "src_path", alloc),
				part           = ystr(d, ch, "part", alloc),
				executable     = ybool(d, ch, "executable"),
				symlink_target = ystr(d, ch, "symlink_target", alloc),
			})
		}
	}
	return out[:]
}

@(private = "file")
ysource_dirs :: proc(d: ^yaml.Document, m: ^yaml.Node, key: string, alloc: runtime.Allocator) -> []Source_Dir {
	node := yaml.map_get(d, m, key)
	if node == nil || node.kind != .Seq {
		return nil
	}
	out := make([dynamic]Source_Dir, 0, len(node.seq), alloc)
	for ch in node.seq {
		if ch != nil && ch.kind == .Map {
			append(&out, Source_Dir{
				src_dir         = ystr(d, ch, "src_dir", alloc),
				dest_prefix     = ystr(d, ch, "dest_prefix", alloc),
				part            = ystr(d, ch, "part", alloc),
				required_marker = ystr(d, ch, "required_marker", alloc),
			})
		}
	}
	return out[:]
}
