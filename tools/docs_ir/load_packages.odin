// Package group decoders and loader for canonical documentation YAML.
package docs_ir

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import yaml "onaz:encoding/yaml"

@(private)
decode_api_items :: proc(c: ^Decode_Ctx, node: yaml.Node_Id) -> ([]Api_Item, Load_Error) {
	seq, serr := as_seq_node(c, node, "expected 'api' sequence")
	if len(serr.message) > 0 {
		return nil, serr
	}
	out: [dynamic]Api_Item
	out.allocator = c.alloc
	for ch := yaml.first_child(c.t, seq); ch != yaml.NO_NODE; ch = yaml.next_sibling(c.t, ch) {
		item := resolve_node(c.t, ch)
		api_map, merr := as_map_node(c, item, "expected api item mapping")
		if len(merr.message) > 0 {
			return nil, merr
		}
		entry: Api_Item
		err: Load_Error
		entry.name, err = map_string(c, api_map, "name")
		if len(err.message) > 0 {
			return nil, err
		}
		entry.sig, err = map_string(c, api_map, "sig")
		if len(err.message) > 0 {
			return nil, err
		}
		entry.brief, err = map_string(c, api_map, "brief")
		if len(err.message) > 0 {
			return nil, err
		}
		entry.details, err = map_string(c, api_map, "details")
		if len(err.message) > 0 {
			return nil, err
		}
		entry.example, err = map_string(c, api_map, "example")
		if len(err.message) > 0 {
			return nil, err
		}
		append(&out, entry)
	}
	return out[:], {}
}

@(private)
decode_ai_guide :: proc(c: ^Decode_Ctx, map_id: yaml.Node_Id) -> (Ai_Guide, Load_Error) {
	ai: Ai_Guide
	err: Load_Error
	ai.purpose, err = map_string(c, map_id, "purpose")
	if len(err.message) > 0 {
		return ai, err
	}
	ai.use_when, err = map_string(c, map_id, "use_when")
	if len(err.message) > 0 {
		return ai, err
	}
	ai.not_when, err = map_string(c, map_id, "not_when")
	if len(err.message) > 0 {
		return ai, err
	}
	ai.memory, err = map_string(c, map_id, "memory")
	if len(err.message) > 0 {
		return ai, err
	}
	ai.errors, err = map_string(c, map_id, "errors")
	if len(err.message) > 0 {
		return ai, err
	}
	if runs_node := map_val_id(c, map_id, "example_runs"); runs_node != yaml.NO_NODE {
		runs, rerr := map_bool(c, map_id, "example_runs", false)
		if len(rerr.message) > 0 {
			return ai, rerr
		}
		ai.example_runs = runs
	}
	ai.example, err = map_string(c, map_id, "example")
	if len(err.message) > 0 {
		return ai, err
	}
	ai.mistakes, err = map_string_seq(c, map_id, "mistakes")
	if len(err.message) > 0 {
		return ai, err
	}
	return ai, {}
}

@(private)
decode_package_spec :: proc(c: ^Decode_Ctx, map_id: yaml.Node_Id) -> (Package_Spec, Load_Error) {
	pkg: Package_Spec
	err: Load_Error
	pkg.import_path, err = map_string(c, map_id, "import")
	if len(err.message) > 0 {
		return pkg, err
	}
	pkg.name, err = map_string(c, map_id, "name")
	if len(err.message) > 0 {
		return pkg, err
	}
	pkg.path, err = map_string(c, map_id, "path")
	if len(err.message) > 0 {
		return pkg, err
	}
	pkg.brief, err = map_string(c, map_id, "brief")
	if len(err.message) > 0 {
		return pkg, err
	}
	pkg.details, err = map_string(c, map_id, "details")
	if len(err.message) > 0 {
		return pkg, err
	}
	pkg.status, err = map_string(c, map_id, "status")
	if len(err.message) > 0 {
		return pkg, err
	}
	if len(pkg.status) == 0 {
		pkg.status = clone_arena_string("stable", c.alloc)
	}
	pkg.guide, err = map_string(c, map_id, "guide")
	if len(err.message) > 0 {
		return pkg, err
	}
	pkg.example, err = map_string(c, map_id, "example")
	if len(err.message) > 0 {
		return pkg, err
	}
	pkg.platforms, err = map_string_seq(c, map_id, "platforms")
	if len(err.message) > 0 {
		return pkg, err
	}
	pkg.wasm_safe, err = map_bool(c, map_id, "wasm_safe")
	if len(err.message) > 0 {
		return pkg, err
	}
	pkg.depends, err = map_string_seq(c, map_id, "depends")
	if len(err.message) > 0 {
		return pkg, err
	}
	pkg.highlights, err = map_string_seq(c, map_id, "highlights")
	if len(err.message) > 0 {
		return pkg, err
	}
	if api_node := map_val_id(c, map_id, "api"); api_node != yaml.NO_NODE {
		pkg.api, err = decode_api_items(c, api_node)
		if len(err.message) > 0 {
			return pkg, err
		}
	}
	if ai_node := map_val_id(c, map_id, "ai"); ai_node != yaml.NO_NODE {
		ai, aerr := decode_ai_guide(c, ai_node)
		if len(aerr.message) > 0 {
			return pkg, aerr
		}
		pkg.ai = ai
	}
	return pkg, {}
}

@(private)
Package_Group_Header :: struct {
	id:          string,
	title:       string,
	description: string,
	imports:     []string,
}

@(private)
decode_package_group_header :: proc(c: ^Decode_Ctx, root: yaml.Node_Id) -> (Package_Group_Header, Load_Error) {
	header: Package_Group_Header
	err: Load_Error
	header.id, err = map_string(c, root, "id")
	if len(err.message) > 0 {
		return header, err
	}
	header.title, err = map_string(c, root, "title")
	if len(err.message) > 0 {
		return header, err
	}
	header.description, err = map_string(c, root, "description")
	if len(err.message) > 0 {
		return header, err
	}
	header.imports, err = map_string_seq(c, root, "packages")
	if len(err.message) > 0 {
		return header, err
	}
	return header, {}
}

@(private)
load_package_file :: proc(
	content_dir: string,
	import_path: string,
	alloc: runtime.Allocator,
	err_alloc: runtime.Allocator,
) -> (Package_Spec, Load_Error) {
	if !strings.has_prefix(import_path, "onaz:") || len(import_path) == len("onaz:") {
		return {}, make_load_error(content_dir, 0, 0, "package import must start with onaz:", err_alloc)
	}
	relative := import_path[len("onaz:"):]
	if strings.contains(relative, "..") {
		return {}, make_load_error(content_dir, 0, 0, "package import path is invalid", err_alloc)
	}
	filename := fmt.aprintf("%s.yaml", relative, allocator = alloc)
	path, jerr := filepath.join({content_dir, "packages", filename}, alloc)
	if jerr != nil {
		return {}, make_load_error(content_dir, 0, 0, "cannot build package file path", err_alloc)
	}
	data, tree, perr := parse_yaml_file(path, err_alloc)
	if len(perr.message) > 0 {
		return {}, perr
	}
	defer delete(data, context.allocator)
	defer yaml.tree_destroy(&tree)
	c := Decode_Ctx{
		t         = &tree,
		file      = path,
		alloc     = alloc,
		err_alloc = err_alloc,
	}
	root, rerr := root_map_node(&c)
	if len(rerr.message) > 0 {
		return {}, rerr
	}
	pkg, serr := decode_package_spec(&c, root)
	if len(serr.message) > 0 {
		return {}, serr
	}
	return pkg, {}
}

@(private)
load_package_group_file :: proc(
	content_dir: string,
	group_id: string,
	alloc: runtime.Allocator,
	err_alloc: runtime.Allocator,
) -> (Package_Group, Load_Error) {
	filename := fmt.aprintf("%s.yaml", group_id, allocator = alloc)
	path, jerr := filepath.join({content_dir, "packages", "groups", filename}, alloc)
	if jerr != nil {
		return {}, make_load_error(content_dir, 0, 0, "cannot build package group path", err_alloc)
	}
	data, tree, perr := parse_yaml_file(path, err_alloc)
	if len(perr.message) > 0 {
		return {}, perr
	}
	defer delete(data, context.allocator)
	defer yaml.tree_destroy(&tree)
	c := Decode_Ctx{
		t         = &tree,
		file      = path,
		alloc     = alloc,
		err_alloc = err_alloc,
	}
	root, rerr := root_map_node(&c)
	if len(rerr.message) > 0 {
		return {}, rerr
	}
	header, herr := decode_package_group_header(&c, root)
	if len(herr.message) > 0 {
		return {}, herr
	}
	group := Package_Group{
		id          = header.id,
		title       = header.title,
		description = header.description,
	}
	if len(group.id) == 0 {
		group.id = group_id
	}
	packages := make([dynamic]Package_Spec, 0, len(header.imports), alloc)
	for import_path in header.imports {
		pkg, ferr := load_package_file(content_dir, import_path, alloc, err_alloc)
		if len(ferr.message) > 0 {
			return {}, ferr
		}
		append(&packages, pkg)
	}
	group.packages = packages[:]
	return group, {}
}

@(private)
collect_unlisted_package_files :: proc(
	content_dir: string,
	groups: []Package_Group,
	alloc: runtime.Allocator,
	err_alloc: runtime.Allocator,
) -> ([]string, Load_Error) {
	packages_dir, jerr := filepath.join({content_dir, "packages"}, alloc)
	if jerr != nil {
		return nil, make_load_error(content_dir, 0, 0, "cannot build packages directory path", err_alloc)
	}
	if !os.exists(packages_dir) {
		return nil, {}
	}
	absolute, aerr := os.get_absolute_path(packages_dir, alloc)
	if aerr != nil {
		return nil, make_load_error(packages_dir, 0, 0, "cannot resolve packages directory", err_alloc)
	}
	out: [dynamic]string
	out.allocator = alloc
	walker := os.walker_create(absolute)
	defer os.walker_destroy(&walker)
	for info in os.walker_walk(&walker) {
		if _, walk_err := os.walker_error(&walker); walk_err != nil {
			return nil, make_load_error(packages_dir, 0, 0, "cannot walk package files", err_alloc)
		}
		relative_raw := strings.trim_left(info.fullpath[len(absolute):], "/\\")
		relative, _ := strings.replace_all(relative_raw, "\\", "/", alloc)
		if info.type == .Directory {
			if relative == "groups" {
				os.walker_skip_dir(&walker)
			}
			continue
		}
		if info.type != .Regular || !strings.has_suffix(relative, ".yaml") {
			continue
		}
		stem := relative[:len(relative) - len(".yaml")]
		import_path := fmt.aprintf("onaz:%s", stem, allocator = alloc)
		listed := false
		for group in groups {
			for pkg in group.packages {
				if pkg.import_path == import_path {
					listed = true
					break
				}
			}
			if listed {
				break
			}
		}
		if !listed {
			append(&out, fmt.aprintf("packages/%s", relative, allocator = alloc))
		}
	}
	if _, walk_err := os.walker_error(&walker); walk_err != nil {
		return nil, make_load_error(packages_dir, 0, 0, "cannot walk package files", err_alloc)
	}
	slice.sort(out[:])
	return out[:], {}
}
