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
	arena:     ^vmem.Arena,
	allocator: runtime.Allocator,
}

// loaded_config_destroy frees all strings/slices allocated for lc.
loaded_config_destroy :: proc(lc: ^Loaded_Config) {
	if lc == nil {
		return
	}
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

@(private, require_results)
resolve_node :: proc(t: ^yaml.Tree, id: yaml.Node_Id) -> yaml.Node_Id {
	cur := id
	for _ in 0 ..< 64 {
		if cur == yaml.NO_NODE || yaml.node_kind(t, cur) != .Alias {
			return cur
		}
		next := yaml.alias_target(t, cur)
		if next == yaml.NO_NODE {
			return yaml.NO_NODE
		}
		cur = next
	}
	return yaml.NO_NODE
}

@(private, require_results)
map_get_id :: proc(t: ^yaml.Tree, map_id: yaml.Node_Id, key: string) -> yaml.Node_Id {
	m := resolve_node(t, map_id)
	if m == yaml.NO_NODE || yaml.node_kind(t, m) != .Map {
		return yaml.NO_NODE
	}
	return yaml.find_key(t, m, key)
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

	tree, yerr := yaml.parse(string(data), yaml.OPTS_DEFAULT, allocator)
	if yerr.code != .None {
		return {}, .Bad_Input
	}
	defer yaml.tree_destroy(&tree)
	if yaml.doc_count(&tree) < 1 {
		return {}, .Bad_Input
	}
	root_id := yaml.doc_root(&tree, 0)
	r := resolve_node(&tree, root_id)
	if r == yaml.NO_NODE || yaml.node_kind(&tree, r) != .Map {
		return {}, .Bad_Input
	}
	d := &tree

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

	if ic := map_get_id(d, r, "icons"); ic != yaml.NO_NODE && yaml.node_kind(d, resolve_node(d, ic)) == .Map {
		icon_map := resolve_node(d, ic)
		cfg.icons = Icon_Files{
			svg_path = ystr(d, icon_map, "svg", alloc),
			png_path = ystr(d, icon_map, "png", alloc),
			ico_path = ystr(d, icon_map, "ico", alloc),
		}
	}
	cfg.additional_files = ysource_files(d, r, "additional_files", alloc)
	cfg.additional_dirs = ysource_dirs(d, r, "additional_dirs", alloc)

	if ln := map_get_id(d, r, "linux"); ln != yaml.NO_NODE && yaml.node_kind(d, resolve_node(d, ln)) == .Map {
		lcfg, lerr := parse_linux_yaml(d, resolve_node(d, ln), alloc)
		if lerr != .None {
			return {}, lerr
		}
		cfg.linux = lcfg
	}
	if wn := map_get_id(d, r, "windows"); wn != yaml.NO_NODE && yaml.node_kind(d, resolve_node(d, wn)) == .Map {
		cfg.windows = parse_windows_yaml(d, resolve_node(d, wn), alloc)
	}
	cfg.script = decode_script_config(d, r, alloc)

	lc.config = cfg
	ok = true
	return lc, .None
}


@(private = "file")
decode_script_config :: proc(d: ^yaml.Tree, r: yaml.Node_Id, alloc: runtime.Allocator) -> Script_Config {
	sc: Script_Config
	sn := map_get_id(d, r, "script")
	if sn == yaml.NO_NODE {
		return sc
	}
	smap_node := resolve_node(d, sn)
	if smap_node == yaml.NO_NODE || yaml.node_kind(d, smap_node) != .Map {
		return sc
	}
	if bn := map_get_id(d, smap_node, "bash"); bn != yaml.NO_NODE {
		bmap := resolve_node(d, bn)
		if bmap != yaml.NO_NODE && yaml.node_kind(d, bmap) == .Map {
			sc.bash = Bash_Script_Config{
				out_dir              = ystr(d, bmap, "out_dir", alloc),
				file_name            = ystr(d, bmap, "file_name", alloc),
				download_base_url    = ystr(d, bmap, "download_base_url", alloc),
				version_url_template = ystr(d, bmap, "version_url_template", alloc),
				manifest_file        = ystr(d, bmap, "manifest_file", alloc),
				quit_command         = ystr(d, bmap, "quit_command", alloc),
				post_install_cmd     = ystr(d, bmap, "post_install_cmd", alloc),
			}
		}
	}
	if pn := map_get_id(d, smap_node, "pwsh"); pn != yaml.NO_NODE {
		pmap := resolve_node(d, pn)
		if pmap != yaml.NO_NODE && yaml.node_kind(d, pmap) == .Map {
			sc.pwsh = Pwsh_Script_Config{
				out_dir              = ystr(d, pmap, "out_dir", alloc),
				file_name            = ystr(d, pmap, "file_name", alloc),
				download_base_url    = ystr(d, pmap, "download_base_url", alloc),
				version_url_template = ystr(d, pmap, "version_url_template", alloc),
				manifest_file        = ystr(d, pmap, "manifest_file", alloc),
				upgrade_code         = ystr(d, pmap, "upgrade_code", alloc),
			}
		}
	}
	return sc
}

@(private = "file", require_results)
parse_linux_yaml :: proc(d: ^yaml.Tree, n: yaml.Node_Id, alloc: runtime.Allocator) -> (Linux_Config, Error) {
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
	if fn := map_get_id(d, n, "formats"); fn != yaml.NO_NODE {
		seq := resolve_node(d, fn)
		if seq != yaml.NO_NODE && yaml.node_kind(d, seq) == .Seq {
			fmts := make([dynamic]Linux_Format, 0, 8, alloc)
			for item := yaml.first_child(d, seq); item != yaml.NO_NODE; item = yaml.next_sibling(d, item) {
				item = resolve_node(d, item)
				if item == yaml.NO_NODE || yaml.node_kind(d, item) != .Scalar {
					return {}, .Bad_Input
				}
				f, fok := parse_linux_fmt_name(yaml.val_text(d, item))
				if !fok {
					return {}, .Bad_Input
				}
				append(&fmts, f)
			}
			c.formats = fmts[:]
		}
	}
	if ln := map_get_id(d, n, "bin_links"); ln != yaml.NO_NODE {
		seq := resolve_node(d, ln)
		if seq != yaml.NO_NODE && yaml.node_kind(d, seq) == .Seq {
			links := make([dynamic]Bin_Link, 0, 8, alloc)
			for item := yaml.first_child(d, seq); item != yaml.NO_NODE; item = yaml.next_sibling(d, item) {
				item = resolve_node(d, item)
				if item != yaml.NO_NODE && yaml.node_kind(d, item) == .Map {
					append(&links, Bin_Link{
						name       = ystr(d, item, "name", alloc),
						target_rel = ystr(d, item, "target_rel", alloc),
					})
				}
			}
			c.bin_links = links[:]
		}
	}
	return c, .None
}

@(private = "file")
parse_windows_yaml :: proc(d: ^yaml.Tree, n: yaml.Node_Id, alloc: runtime.Allocator) -> Windows_Config {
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
	if fn := map_get_id(d, n, "features"); fn != yaml.NO_NODE {
		seq := resolve_node(d, fn)
		if seq != yaml.NO_NODE && yaml.node_kind(d, seq) == .Seq {
			list := make([dynamic]Feature_Spec, 0, 8, alloc)
			for item := yaml.first_child(d, seq); item != yaml.NO_NODE; item = yaml.next_sibling(d, item) {
				item = resolve_node(d, item)
				if item != yaml.NO_NODE && yaml.node_kind(d, item) == .Map {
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
	}
	if rn := map_get_id(d, n, "registry_entries"); rn != yaml.NO_NODE {
		seq := resolve_node(d, rn)
		if seq != yaml.NO_NODE && yaml.node_kind(d, seq) == .Seq {
			list := make([dynamic]Registry_Entry, 0, 8, alloc)
			for item := yaml.first_child(d, seq); item != yaml.NO_NODE; item = yaml.next_sibling(d, item) {
				item = resolve_node(d, item)
				if item != yaml.NO_NODE && yaml.node_kind(d, item) == .Map {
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
	}
	if pn := map_get_id(d, n, "extra_properties"); pn != yaml.NO_NODE {
		seq := resolve_node(d, pn)
		if seq != yaml.NO_NODE && yaml.node_kind(d, seq) == .Seq {
			list := make([dynamic]Property_KV, 0, 8, alloc)
			for item := yaml.first_child(d, seq); item != yaml.NO_NODE; item = yaml.next_sibling(d, item) {
				item = resolve_node(d, item)
				if item != yaml.NO_NODE && yaml.node_kind(d, item) == .Map {
					append(&list, Property_KV{
						name  = ystr(d, item, "name", alloc),
						value = ystr(d, item, "value", alloc),
					})
				}
			}
			c.extra_properties = list[:]
		}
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
ystr :: proc(d: ^yaml.Tree, m: yaml.Node_Id, key: string, alloc: runtime.Allocator) -> string {
	n := map_get_id(d, m, key)
	if n == yaml.NO_NODE {
		return ""
	}
	n = resolve_node(d, n)
	if n == yaml.NO_NODE || yaml.node_kind(d, n) != .Scalar {
		return ""
	}
	out, err := strings.clone(yaml.val_text(d, n), alloc)
	if err != nil {
		return ""
	}
	return out
}

@(private = "file")
ybool :: proc(d: ^yaml.Tree, m: yaml.Node_Id, key: string, fallback := false) -> bool {
	n := map_get_id(d, m, key)
	if n == yaml.NO_NODE {
		return fallback
	}
	b, ok := yaml.as_bool(d, n)
	return b if ok else fallback
}

@(private = "file")
yint :: proc(d: ^yaml.Tree, m: yaml.Node_Id, key: string) -> (i64, bool) {
	n := map_get_id(d, m, key)
	if n == yaml.NO_NODE {
		return 0, false
	}
	return yaml.as_int(d, n)
}

@(private = "file")
ystr_list :: proc(d: ^yaml.Tree, m: yaml.Node_Id, key: string, alloc: runtime.Allocator) -> []string {
	node := map_get_id(d, m, key)
	if node == yaml.NO_NODE {
		return nil
	}
	node = resolve_node(d, node)
	if node == yaml.NO_NODE || yaml.node_kind(d, node) != .Seq {
		return nil
	}
	out := make([dynamic]string, 0, 8, alloc)
	for ch := yaml.first_child(d, node); ch != yaml.NO_NODE; ch = yaml.next_sibling(d, ch) {
		ch_id := resolve_node(d, ch)
		if ch_id != yaml.NO_NODE && yaml.node_kind(d, ch_id) == .Scalar {
			if s, err := strings.clone(yaml.val_text(d, ch_id), alloc); err == nil {
				append(&out, s)
			}
		}
	}
	return out[:]
}

@(private = "file")
ysource_files :: proc(d: ^yaml.Tree, m: yaml.Node_Id, key: string, alloc: runtime.Allocator) -> []Source_File {
	node := map_get_id(d, m, key)
	if node == yaml.NO_NODE {
		return nil
	}
	node = resolve_node(d, node)
	if node == yaml.NO_NODE || yaml.node_kind(d, node) != .Seq {
		return nil
	}
	out := make([dynamic]Source_File, 0, 8, alloc)
	for ch := yaml.first_child(d, node); ch != yaml.NO_NODE; ch = yaml.next_sibling(d, ch) {
		ci := resolve_node(d, ch)
		if ci != yaml.NO_NODE && yaml.node_kind(d, ci) == .Map {
			append(&out, Source_File{
				rel_path       = ystr(d, ci, "rel_path", alloc),
				src_path       = ystr(d, ci, "src_path", alloc),
				part           = ystr(d, ci, "part", alloc),
				executable     = ybool(d, ci, "executable"),
				symlink_target = ystr(d, ci, "symlink_target", alloc),
			})
		}
	}
	return out[:]
}

@(private = "file")
ysource_dirs :: proc(d: ^yaml.Tree, m: yaml.Node_Id, key: string, alloc: runtime.Allocator) -> []Source_Dir {
	node := map_get_id(d, m, key)
	if node == yaml.NO_NODE {
		return nil
	}
	node = resolve_node(d, node)
	if node == yaml.NO_NODE || yaml.node_kind(d, node) != .Seq {
		return nil
	}
	out := make([dynamic]Source_Dir, 0, 8, alloc)
	for ch := yaml.first_child(d, node); ch != yaml.NO_NODE; ch = yaml.next_sibling(d, ch) {
		ci := resolve_node(d, ch)
		if ci != yaml.NO_NODE && yaml.node_kind(d, ci) == .Map {
			append(&out, Source_Dir{
				src_dir         = ystr(d, ci, "src_dir", alloc),
				dest_prefix     = ystr(d, ci, "dest_prefix", alloc),
				part            = ystr(d, ci, "part", alloc),
				required_marker = ystr(d, ci, "required_marker", alloc),
			})
		}
	}
	return out[:]
}
