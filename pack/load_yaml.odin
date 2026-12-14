// Compose-style YAML loader for onaz:pack: parses a `.yml`/`.yaml` file
// via onaz:yaml into a pack.Config ready for run_linux / run_windows /
// run_bash / run_pwsh. Call loaded_config_destroy(&lc) when done.
package pack

import "base:runtime"
import vmem "core:mem/virtual"
import "core:os"
import "core:strings"
import yaml "onaz:yaml"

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
	if lc.arena != nil {
		vmem.arena_destroy(lc.arena)
		free(lc.arena, lc.allocator)
	}
	yaml.document_destroy(&lc.doc)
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
	doc, yerr := yaml.parse(string(data), allocator)
	if yerr.kind != .None {
		yaml.document_destroy(&doc)
		return {}, .Bad_Input
	}
	ok := false
	defer if !ok {
		loaded_config_destroy(&lc)
	}
	lc.doc = doc
	lc.allocator = allocator
	if doc.root == nil || doc.root.kind != .Mapping {
		return {}, .Bad_Input
	}

	arena, perr := new(vmem.Arena, allocator)
	if perr != nil || arena == nil {
		return {}, .Alloc_Failed
	}
	lc.arena = arena
	if aerr := vmem.arena_init_growing(arena); aerr != nil {
		return {}, .Alloc_Failed
	}
	alloc := vmem.arena_allocator(arena)

	r := doc.root
	cfg := Config{}
	cfg.name = ystr(r, "name")
	cfg.id = ystr(r, "id")
	cfg.version = ystr(r, "version")
	cfg.version_file = ystr(r, "version_file")
	if rel, rok := yint(r, "release"); rok && rel > 0 {
		cfg.release = u32(rel)
	}
	cfg.summary = ystr(r, "summary")
	cfg.description = ystr(r, "description")
	cfg.author = ystr(r, "author")
	cfg.maintainer = ystr(r, "maintainer")
	cfg.license = ystr(r, "license")
	cfg.homepage = ystr(r, "homepage")
	cfg.section = ystr(r, "section")
	cfg.group = ystr(r, "group")
	cfg.generic_name = ystr(r, "generic_name")
	cfg.categories = ystr_list(r, "categories", alloc)
	cfg.keywords = ystr_list(r, "keywords", alloc)
	cfg.wm_class = ystr(r, "wm_class")
	cfg.out_dir = ystr(r, "out_dir")
	cfg.verbose = ybool(r, "verbose")
	if mt, mok := yint(r, "mtime"); mok && mt > 0 {
		cfg.mtime = u64(mt)
	}

	if ic := yaml.map_get(r, "icons"); ic != nil && ic.kind == .Mapping {
		cfg.icons = Icon_Files{
			svg_path = ystr(ic, "svg"),
			png_path = ystr(ic, "png"),
			ico_path = ystr(ic, "ico"),
		}
	}
	cfg.additional_files = ysource_files(r, "additional_files", alloc)
	cfg.additional_dirs = ysource_dirs(r, "additional_dirs", alloc)

	if ln := yaml.map_get(r, "linux"); ln != nil && ln.kind == .Mapping {
		lcfg, lerr := parse_linux_yaml(ln, alloc)
		if lerr != .None {
			return {}, lerr
		}
		cfg.linux = lcfg
	}
	if wn := yaml.map_get(r, "windows"); wn != nil && wn.kind == .Mapping {
		cfg.windows = parse_windows_yaml(wn, alloc)
	}
	if sn := yaml.map_get(r, "script"); sn != nil && sn.kind == .Mapping {
		if bn := yaml.map_get(sn, "bash"); bn != nil && bn.kind == .Mapping {
			cfg.script.bash = Bash_Script_Config{
				out_dir = ystr(bn, "out_dir"),
				file_name = ystr(bn, "file_name"),
				download_base_url = ystr(bn, "download_base_url"),
				version_url_template = ystr(bn, "version_url_template"),
				manifest_file = ystr(bn, "manifest_file"),
				quit_command = ystr(bn, "quit_command"),
				post_install_cmd = ystr(bn, "post_install_cmd"),
			}
		}
		if pn := yaml.map_get(sn, "pwsh"); pn != nil && pn.kind == .Mapping {
			cfg.script.pwsh = Pwsh_Script_Config{
				out_dir = ystr(pn, "out_dir"),
				file_name = ystr(pn, "file_name"),
				download_base_url = ystr(pn, "download_base_url"),
				version_url_template = ystr(pn, "version_url_template"),
				manifest_file = ystr(pn, "manifest_file"),
				upgrade_code = ystr(pn, "upgrade_code"),
			}
		}
	}

	lc.config = cfg
	ok = true
	return lc, .None
}

@(private = "file", require_results)
parse_linux_yaml :: proc(n: ^yaml.Node, alloc: runtime.Allocator) -> (Linux_Config, Error) {
	c := Linux_Config{
		out_dir = ystr(n, "out_dir"),
		arch = ystr(n, "arch"),
		bin_dir = ystr(n, "bin_dir"),
		binaries = ysource_files(n, "binaries", alloc),
		extra_files = ysource_files(n, "extra_files", alloc),
		extra_dirs = ysource_dirs(n, "extra_dirs", alloc),
		lib_dir = ystr(n, "lib_dir"),
		bin_link_dir = ystr(n, "bin_link_dir"),
		desktop_exec = ystr(n, "desktop_exec"),
		desktop_override = ystr(n, "desktop_override"),
		deb_depends = ystr_list(n, "deb_depends", alloc),
		rpm_requires = ystr_list(n, "rpm_requires", alloc),
		pacman_depends = ystr_list(n, "pacman_depends", alloc),
		quit_command = ystr(n, "quit_command"),
		post_install_cmd = ystr(n, "post_install_cmd"),
		setup_exe_path = ystr(n, "setup_exe_path"),
		setup_exe_name = ystr(n, "setup_exe_name"),
		appimage_runtime_path = ystr(n, "appimage_runtime_path"),
		manifest_file = ystr(n, "manifest_file"),
		file_prefix = ystr(n, "file_prefix"),
		keep_existing = ybool(n, "keep_existing"),
	}
	if fn := yaml.map_get(n, "formats"); fn != nil && fn.kind == .Sequence {
		fmts := make([dynamic]Linux_Format, 0, len(fn.seq), alloc)
		for item in fn.seq {
			s, ok := yaml.as_string(item)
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
	if ln := yaml.map_get(n, "bin_links"); ln != nil && ln.kind == .Sequence {
		links := make([dynamic]Bin_Link, 0, len(ln.seq), alloc)
		for item in ln.seq {
			if item != nil && item.kind == .Mapping {
				append(&links, Bin_Link{name = ystr(item, "name"), target_rel = ystr(item, "target_rel")})
			}
		}
		c.bin_links = links[:]
	}
	return c, .None
}

@(private = "file")
parse_windows_yaml :: proc(n: ^yaml.Node, alloc: runtime.Allocator) -> Windows_Config {
	c := Windows_Config{
		out_dir = ystr(n, "out_dir"),
		bin_dir = ystr(n, "bin_dir"),
		binaries = ysource_files(n, "binaries", alloc),
		extra_files = ysource_files(n, "extra_files", alloc),
		extra_dirs = ysource_dirs(n, "extra_dirs", alloc),
		upgrade_code = ystr(n, "upgrade_code"),
		folder_short = ystr(n, "folder_short"),
		own_reg_key = ystr(n, "own_reg_key"),
		file_prefix = ystr(n, "file_prefix"),
		cabinet_name = ystr(n, "cabinet_name"),
		app_exe_rel = ystr(n, "app_exe_rel"),
		path_feature = ystr(n, "path_feature"),
		create_shortcuts = ybool(n, "create_shortcuts"),
		shortcut_description = ystr(n, "shortcut_description"),
		quit_args = ystr(n, "quit_args"),
		uninstall_cleanup_args = ystr(n, "uninstall_cleanup_args"),
		launch_silent_args = ystr(n, "launch_silent_args"),
		firewall_rule_name = ystr(n, "firewall_rule_name"),
		done_steps_heading = ystr(n, "done_steps_heading"),
		done_steps = ystr_list(n, "done_steps", alloc),
		done_note = ystr(n, "done_note"),
		done_folder_rel = ystr(n, "done_folder_rel"),
		done_folder_button = ystr(n, "done_folder_button"),
		cli_only_hint = ystr(n, "cli_only_hint"),
		setup_ui_dll_path = ystr(n, "setup_ui_dll_path"),
		setup_ui_filename = ystr(n, "setup_ui_filename"),
		manifest_file = ystr(n, "manifest_file"),
		test_mode = ybool(n, "test_mode"),
		keep_existing = ybool(n, "keep_existing"),
		emit_pwsh_script = ybool(n, "emit_pwsh_script"),
	}
	if fn := yaml.map_get(n, "features"); fn != nil && fn.kind == .Sequence {
		list := make([dynamic]Feature_Spec, 0, len(fn.seq), alloc)
		for item in fn.seq {
			if item != nil && item.kind == .Mapping {
				append(&list, Feature_Spec{
					id = ystr(item, "id"),
					title = ystr(item, "title"),
					description = ystr(item, "description"),
					checkbox_prop = ystr(item, "checkbox_prop"),
					default_on = ybool(item, "default_on", true),
				})
			}
		}
		c.features = list[:]
	}
	if rn := yaml.map_get(n, "registry_entries"); rn != nil && rn.kind == .Sequence {
		list := make([dynamic]Registry_Entry, 0, len(rn.seq), alloc)
		for item in rn.seq {
			if item != nil && item.kind == .Mapping {
				root := i32(-1)
				if rv, rok := yint(item, "root"); rok {
					root = i32(rv)
				}
				append(&list, Registry_Entry{
					root = root,
					key = ystr(item, "key"),
					name = ystr(item, "name"),
					value = ystr(item, "value"),
					target_file_rel = ystr(item, "target_file_rel"),
					value_is_file_ref = ybool(item, "value_is_file_ref"),
					feature = ystr(item, "feature"),
				})
			}
		}
		c.registry_entries = list[:]
	}
	if pn := yaml.map_get(n, "extra_properties"); pn != nil && pn.kind == .Sequence {
		list := make([dynamic]Property_KV, 0, len(pn.seq), alloc)
		for item in pn.seq {
			if item != nil && item.kind == .Mapping {
				append(&list, Property_KV{name = ystr(item, "name"), value = ystr(item, "value")})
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
	case "deb": return .Deb, true
	case "rpm": return .Rpm, true
	case "pacman": return .Pacman, true
	case "tar": return .Tar, true
	case "run": return .Run, true
	case "appimage": return .AppImage, true
	case "bash", "script", "bash_script": return .Bash_Script, true
	}
	return .Deb, false
}

@(private = "file")
ystr :: proc(m: ^yaml.Node, key: string) -> string {
	s, ok := yaml.as_string(yaml.map_get(m, key))
	return s if ok else ""
}

@(private = "file")
ybool :: proc(m: ^yaml.Node, key: string, fallback := false) -> bool {
	b, ok := yaml.as_bool(yaml.map_get(m, key))
	return b if ok else fallback
}

@(private = "file")
yint :: proc(m: ^yaml.Node, key: string) -> (i64, bool) {
	return yaml.as_int(yaml.map_get(m, key))
}

@(private = "file")
ystr_list :: proc(m: ^yaml.Node, key: string, alloc: runtime.Allocator) -> []string {
	node := yaml.map_get(m, key)
	if node == nil || node.kind != .Sequence {
		return nil
	}
	out := make([dynamic]string, 0, len(node.seq), alloc)
	for ch in node.seq {
		if s, ok := yaml.as_string(ch); ok {
			append(&out, s)
		}
	}
	return out[:]
}

@(private = "file")
ysource_files :: proc(m: ^yaml.Node, key: string, alloc: runtime.Allocator) -> []Source_File {
	node := yaml.map_get(m, key)
	if node == nil || node.kind != .Sequence {
		return nil
	}
	out := make([dynamic]Source_File, 0, len(node.seq), alloc)
	for ch in node.seq {
		if ch != nil && ch.kind == .Mapping {
			append(&out, Source_File{
				rel_path = ystr(ch, "rel_path"),
				src_path = ystr(ch, "src_path"),
				part = ystr(ch, "part"),
				executable = ybool(ch, "executable"),
				symlink_target = ystr(ch, "symlink_target"),
			})
		}
	}
	return out[:]
}

@(private = "file")
ysource_dirs :: proc(m: ^yaml.Node, key: string, alloc: runtime.Allocator) -> []Source_Dir {
	node := yaml.map_get(m, key)
	if node == nil || node.kind != .Sequence {
		return nil
	}
	out := make([dynamic]Source_Dir, 0, len(node.seq), alloc)
	for ch in node.seq {
		if ch != nil && ch.kind == .Mapping {
			append(&out, Source_Dir{
				src_dir = ystr(ch, "src_dir"),
				dest_prefix = ystr(ch, "dest_prefix"),
				part = ystr(ch, "part"),
				required_marker = ystr(ch, "required_marker"),
			})
		}
	}
	return out[:]
}
