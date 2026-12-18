// Package group decoders and loader for canonical documentation YAML.
package docs_ir

import "base:runtime"
import "core:fmt"
import "core:path/filepath"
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
	return pkg, {}
}

@(private)
decode_package_group :: proc(c: ^Decode_Ctx, root: yaml.Node_Id) -> (Package_Group, Load_Error) {
	group: Package_Group
	err: Load_Error
	group.id, err = map_string(c, root, "id")
	if len(err.message) > 0 {
		return group, err
	}
	group.title, err = map_string(c, root, "title")
	if len(err.message) > 0 {
		return group, err
	}
	group.description, err = map_string(c, root, "description")
	if len(err.message) > 0 {
		return group, err
	}
	pkgs_node := map_val_id(c, root, "packages")
	if pkgs_node == yaml.NO_NODE {
		return group, {}
	}
	seq, serr := as_seq_node(c, pkgs_node, "expected 'packages' sequence")
	if len(serr.message) > 0 {
		return group, serr
	}
	out: [dynamic]Package_Spec
	out.allocator = c.alloc
	for ch := yaml.first_child(c.t, seq); ch != yaml.NO_NODE; ch = yaml.next_sibling(c.t, ch) {
		item := resolve_node(c.t, ch)
		pkg_map, merr := as_map_node(c, item, "expected package mapping")
		if len(merr.message) > 0 {
			return group, merr
		}
		pkg, perr := decode_package_spec(c, pkg_map)
		if len(perr.message) > 0 {
			return group, perr
		}
		append(&out, pkg)
	}
	group.packages = out[:]
	return group, {}
}

@(private)
load_package_group_file :: proc(
	content_dir: string,
	group_id: string,
	alloc: runtime.Allocator,
	err_alloc: runtime.Allocator,
) -> (Package_Group, Load_Error) {
	filename := fmt.aprintf("%s.yaml", group_id, allocator = alloc)
	path, jerr := filepath.join({content_dir, "packages", filename}, alloc)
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
	group, gerr := decode_package_group(&c, root)
	if len(gerr.message) > 0 {
		return group, gerr
	}
	if len(group.id) == 0 {
		group.id = group_id
	}
	return group, {}
}
