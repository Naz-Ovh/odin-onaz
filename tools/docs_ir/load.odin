// YAML loader for the canonical documentation catalog.
package docs_ir

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import vmem "core:mem/virtual"
import yaml "onaz:encoding/yaml"

Decode_Ctx :: struct {
	t:         ^yaml.Tree,
	file:      string,
	alloc:     runtime.Allocator,
	err_alloc: runtime.Allocator,
}

Section_Draft :: struct {
	id:        string,
	folder:    string,
	title:     string,
	page_keys: []string,
}

Index_Data :: struct {
	site:           Site_Config,
	sections:       []Section_Draft,
	package_groups: []string,
}

@(private)
clone_err_text :: proc(text: string, allocator: runtime.Allocator) -> string {
	if len(text) == 0 {
		return ""
	}
	out, _ := strings.clone(text, allocator)
	return out
}

@(private)
make_load_error :: proc(file: string, line, col: u32, message: string, allocator: runtime.Allocator) -> Load_Error {
	return Load_Error{
		file    = clone_err_text(file, allocator),
		line    = line,
		col     = col,
		message = clone_err_text(message, allocator),
	}
}

@(private)
clone_arena_string :: proc(text: string, alloc: runtime.Allocator) -> string {
	if len(text) == 0 {
		return ""
	}
	out, _ := strings.clone(text, alloc)
	return out
}

@(private)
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

@(private)
ctx_error :: proc(c: ^Decode_Ctx, node: yaml.Node_Id, message: string) -> Load_Error {
	line, col := yaml.node_pos(c.t, node)
	return make_load_error(c.file, line, col, message, c.err_alloc)
}

@(private)
map_val_id :: proc(c: ^Decode_Ctx, map_id: yaml.Node_Id, key: string) -> yaml.Node_Id {
	m := resolve_node(c.t, map_id)
	if m == yaml.NO_NODE || yaml.node_kind(c.t, m) != .Map {
		return yaml.NO_NODE
	}
	entry := yaml.find_key(c.t, m, key)
	if entry == yaml.NO_NODE {
		return yaml.NO_NODE
	}
	return resolve_node(c.t, entry)
}

@(private)
as_map_node :: proc(c: ^Decode_Ctx, node: yaml.Node_Id, message: string) -> (yaml.Node_Id, Load_Error) {
	resolved := resolve_node(c.t, node)
	if resolved == yaml.NO_NODE || yaml.node_kind(c.t, resolved) != .Map {
		return yaml.NO_NODE, ctx_error(c, resolved, message)
	}
	return resolved, {}
}

@(private)
as_seq_node :: proc(c: ^Decode_Ctx, node: yaml.Node_Id, message: string) -> (yaml.Node_Id, Load_Error) {
	resolved := resolve_node(c.t, node)
	if resolved == yaml.NO_NODE || yaml.node_kind(c.t, resolved) != .Seq {
		return yaml.NO_NODE, ctx_error(c, resolved, message)
	}
	return resolved, {}
}

@(private)
decode_string_node :: proc(c: ^Decode_Ctx, node: yaml.Node_Id, message: string) -> (string, Load_Error) {
	resolved := resolve_node(c.t, node)
	if resolved == yaml.NO_NODE {
		return "", {}
	}
	kind := yaml.node_kind(c.t, resolved)
	if kind == .Null {
		return "", {}
	}
	if kind != .Scalar {
		return "", ctx_error(c, resolved, message)
	}
	return clone_arena_string(yaml.val_text(c.t, resolved), c.alloc), {}
}

@(private)
map_string :: proc(c: ^Decode_Ctx, map_id: yaml.Node_Id, key: string) -> (string, Load_Error) {
	entry := map_val_id(c, map_id, key)
	if entry == yaml.NO_NODE {
		return "", {}
	}
	return decode_string_node(c, entry, "expected string value")
}

@(private)
map_bool :: proc(c: ^Decode_Ctx, map_id: yaml.Node_Id, key: string, fallback := false) -> (bool, Load_Error) {
	entry := map_val_id(c, map_id, key)
	if entry == yaml.NO_NODE {
		return fallback, {}
	}
	if yaml.node_kind(c.t, entry) != .Scalar {
		return fallback, ctx_error(c, entry, "expected boolean value")
	}
	value, ok := yaml.as_bool(c.t, entry)
	if !ok {
		return fallback, ctx_error(c, entry, "expected boolean value")
	}
	return value, {}
}

@(private)
decode_string_seq :: proc(c: ^Decode_Ctx, node: yaml.Node_Id) -> ([]string, Load_Error) {
	seq, serr := as_seq_node(c, node, "expected sequence of strings")
	if len(serr.message) > 0 {
		return nil, serr
	}
	out: [dynamic]string
	out.allocator = c.alloc
	for ch := yaml.first_child(c.t, seq); ch != yaml.NO_NODE; ch = yaml.next_sibling(c.t, ch) {
		item := resolve_node(c.t, ch)
		if item == yaml.NO_NODE {
			return nil, ctx_error(c, item, "expected string item")
		}
		kind := yaml.node_kind(c.t, item)
		if kind != .Scalar && kind != .Null {
			return nil, ctx_error(c, item, "expected string item")
		}
		if kind == .Null {
			append(&out, "")
		} else {
			append(&out, clone_arena_string(yaml.val_text(c.t, item), c.alloc))
		}
	}
	return out[:], {}
}

@(private)
map_string_seq :: proc(c: ^Decode_Ctx, map_id: yaml.Node_Id, key: string) -> ([]string, Load_Error) {
	entry := map_val_id(c, map_id, key)
	if entry == yaml.NO_NODE {
		return nil, {}
	}
	return decode_string_seq(c, entry)
}

@(private)
parse_yaml_file :: proc(path: string, err_alloc: runtime.Allocator) -> (data: []byte, tree: yaml.Tree, err: Load_Error) {
	raw, rerr := os.read_entire_file(path, context.allocator)
	if rerr != nil {
		return nil, {}, make_load_error(path, 0, 0, "cannot read file", err_alloc)
	}
	parsed, yerr := yaml.parse(string(raw), yaml.OPTS_DEFAULT, context.allocator)
	if yerr.code != .None {
		delete(raw, context.allocator)
		return nil, {}, make_load_error(path, yerr.line, yerr.col, yaml.error_string(yerr.code), err_alloc)
	}
	if yaml.doc_count(&parsed) < 1 {
		yaml.tree_destroy(&parsed)
		delete(raw, context.allocator)
		return nil, {}, make_load_error(path, 0, 0, "empty YAML document", err_alloc)
	}
	return raw, parsed, {}
}

@(private)
root_map_node :: proc(c: ^Decode_Ctx) -> (yaml.Node_Id, Load_Error) {
	root := resolve_node(c.t, yaml.doc_root(c.t, 0))
	if root == yaml.NO_NODE || yaml.node_kind(c.t, root) != .Map {
		return yaml.NO_NODE, ctx_error(c, root, "expected mapping at document root")
	}
	return root, {}
}

@(private)
decode_site_config :: proc(c: ^Decode_Ctx, root: yaml.Node_Id) -> (Site_Config, Load_Error) {
	site: Site_Config
	site_node := map_val_id(c, root, "site")
	if site_node == yaml.NO_NODE {
		return site, {}
	}
	site_map, merr := as_map_node(c, site_node, "expected 'site' mapping")
	if len(merr.message) > 0 {
		return site, merr
	}
	err: Load_Error
	site.name, err = map_string(c, site_map, "name")
	if len(err.message) > 0 {
		return site, err
	}
	site.tagline, err = map_string(c, site_map, "tagline")
	if len(err.message) > 0 {
		return site, err
	}
	site.base_url, err = map_string(c, site_map, "base_url")
	if len(err.message) > 0 {
		return site, err
	}
	site.docs_base_path, err = map_string(c, site_map, "docs_base_path")
	if len(err.message) > 0 {
		return site, err
	}
	if len(site.docs_base_path) == 0 {
		site.docs_base_path = clone_arena_string("/docs", c.alloc)
	}
	site.repo_url, err = map_string(c, site_map, "repo_url")
	if len(err.message) > 0 {
		return site, err
	}
	site.license, err = map_string(c, site_map, "license")
	if len(err.message) > 0 {
		return site, err
	}
	return site, {}
}

@(private)
decode_section_drafts :: proc(c: ^Decode_Ctx, root: yaml.Node_Id) -> ([]Section_Draft, Load_Error) {
	node := map_val_id(c, root, "sections")
	if node == yaml.NO_NODE {
		return nil, {}
	}
	seq, serr := as_seq_node(c, node, "expected 'sections' sequence")
	if len(serr.message) > 0 {
		return nil, serr
	}
	out: [dynamic]Section_Draft
	out.allocator = c.alloc
	for ch := yaml.first_child(c.t, seq); ch != yaml.NO_NODE; ch = yaml.next_sibling(c.t, ch) {
		item := resolve_node(c.t, ch)
		sec_map, merr := as_map_node(c, item, "expected section mapping")
		if len(merr.message) > 0 {
			return nil, merr
		}
		draft: Section_Draft
		err: Load_Error
		draft.id, err = map_string(c, sec_map, "id")
		if len(err.message) > 0 {
			return nil, err
		}
		draft.folder, err = map_string(c, sec_map, "folder")
		if len(err.message) > 0 {
			return nil, err
		}
		draft.title, err = map_string(c, sec_map, "title")
		if len(err.message) > 0 {
			return nil, err
		}
		draft.page_keys, err = map_string_seq(c, sec_map, "pages")
		if len(err.message) > 0 {
			return nil, err
		}
		append(&out, draft)
	}
	return out[:], {}
}

@(private)
load_index_file :: proc(path: string, alloc: runtime.Allocator, err_alloc: runtime.Allocator) -> (Index_Data, Load_Error) {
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
	idx: Index_Data
	err: Load_Error
	idx.site, err = decode_site_config(&c, root)
	if len(err.message) > 0 {
		return {}, err
	}
	idx.sections, err = decode_section_drafts(&c, root)
	if len(err.message) > 0 {
		return {}, err
	}
	idx.package_groups, err = map_string_seq(&c, root, "package_groups")
	if len(err.message) > 0 {
		return {}, err
	}
	return idx, {}
}

@(private)
decode_page_fields :: proc(c: ^Decode_Ctx, root: yaml.Node_Id, page: ^Page) -> Load_Error {
	err: Load_Error
	page.key, err = map_string(c, root, "key")
	if len(err.message) > 0 {
		return err
	}
	page.slug, err = map_string(c, root, "slug")
	if len(err.message) > 0 {
		return err
	}
	if len(page.slug) == 0 {
		page.slug = clone_arena_string(page.key, c.alloc)
	}
	page.title, err = map_string(c, root, "title")
	if len(err.message) > 0 {
		return err
	}
	page.brief, err = map_string(c, root, "brief")
	if len(err.message) > 0 {
		return err
	}
	page.aliases, err = map_string_seq(c, root, "aliases")
	if len(err.message) > 0 {
		return err
	}
	page.see, err = map_string_seq(c, root, "see")
	if len(err.message) > 0 {
		return err
	}
	blocks_node := map_val_id(c, root, "blocks")
	if blocks_node != yaml.NO_NODE {
		page.blocks, err = decode_blocks_node(c, blocks_node, 0)
		if len(err.message) > 0 {
			return err
		}
	}
	return {}
}

@(private)
load_page_file :: proc(
	content_dir: string,
	key: string,
	folder: string,
	alloc: runtime.Allocator,
	err_alloc: runtime.Allocator,
) -> (Page, Load_Error) {
	filename := fmt.aprintf("%s.yaml", key, allocator = alloc)
	path, jerr := filepath.join({content_dir, "pages", filename}, alloc)
	if jerr != nil {
		return {}, make_load_error(content_dir, 0, 0, "cannot build page path", err_alloc)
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
	page := Page{folder = folder}
	if err := decode_page_fields(&c, root, &page); len(err.message) > 0 {
		return {}, err
	}
	return page, {}
}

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

@(private)
load_catalog_into :: proc(lc: ^Loaded_Catalog, content_dir: string, err_alloc: runtime.Allocator) -> Load_Error {
	alloc := vmem.arena_allocator(&lc.arena)
	index_path, jerr := filepath.join({content_dir, "index.yaml"}, alloc)
	if jerr != nil {
		return make_load_error(content_dir, 0, 0, "cannot build index path", err_alloc)
	}
	idx, ierr := load_index_file(index_path, alloc, err_alloc)
	if len(ierr.message) > 0 {
		return ierr
	}
	cat := Catalog{site = idx.site}
	sections := make([]Section, len(idx.sections), alloc)
	for draft, si in idx.sections {
		pages := make([]Page, len(draft.page_keys), alloc)
		for key, pi in draft.page_keys {
			page, perr := load_page_file(content_dir, key, draft.folder, alloc, err_alloc)
			if len(perr.message) > 0 {
				return perr
			}
			pages[pi] = page
		}
		sections[si] = Section{
			id     = draft.id,
			folder = draft.folder,
			title  = draft.title,
			pages  = pages,
		}
	}
	groups := make([]Package_Group, len(idx.package_groups), alloc)
	for group_id, gi in idx.package_groups {
		group, gerr := load_package_group_file(content_dir, group_id, alloc, err_alloc)
		if len(gerr.message) > 0 {
			return gerr
		}
		groups[gi] = group
	}
	cat.sections = sections
	cat.package_groups = groups
	lc.catalog = cat
	return {}
}

// load_catalog reads index.yaml, pages/*.yaml, and packages/*.yaml into an arena.
@(require_results)
load_catalog :: proc(content_dir: string, err_allocator := context.allocator) -> (Loaded_Catalog, Load_Error) {
	if len(content_dir) == 0 {
		return {}, make_load_error("", 0, 0, "content directory is empty", err_allocator)
	}
	lc: Loaded_Catalog
	if aerr := vmem.arena_init_growing(&lc.arena); aerr != nil {
		return {}, make_load_error("", 0, 0, "failed to initialize catalog arena", err_allocator)
	}
	err := load_catalog_into(&lc, content_dir, err_allocator)
	if len(err.message) > 0 {
		loaded_catalog_destroy(&lc)
		return {}, err
	}
	return lc, {}
}
