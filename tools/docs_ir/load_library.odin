// Library site.yaml decoder and menu page loader for key libraries.
package docs_ir

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import yaml "onaz:encoding/yaml"

@(private)
Library_Menu_Draft :: struct {
	title: string,
	pages: []string,
}

@(private)
Library_Draft :: struct {
	id:       string,
	name:     string,
	tagline:  string,
	accent:   string,
	packages: []string,
	landing:  Library_Landing,
	menu:     []Library_Menu_Draft,
}

@(private)
decode_landing_numbers :: proc(c: ^Decode_Ctx, node: yaml.Node_Id) -> ([]Library_Landing_Number, Load_Error) {
	seq, serr := as_seq_node(c, node, "expected landing 'numbers' sequence")
	if len(serr.message) > 0 {
		return nil, serr
	}
	out: [dynamic]Library_Landing_Number
	out.allocator = c.alloc
	for ch := yaml.first_child(c.t, seq); ch != yaml.NO_NODE; ch = yaml.next_sibling(c.t, ch) {
		item := resolve_node(c.t, ch)
		item_map, merr := as_map_node(c, item, "expected landing number mapping")
		if len(merr.message) > 0 {
			return nil, merr
		}
		number: Library_Landing_Number
		err: Load_Error
		number.label, err = map_string(c, item_map, "label")
		if len(err.message) > 0 {
			return nil, err
		}
		number.value, err = map_string(c, item_map, "value")
		if len(err.message) > 0 {
			return nil, err
		}
		number.note, err = map_string(c, item_map, "note")
		if len(err.message) > 0 {
			return nil, err
		}
		append(&out, number)
	}
	return out[:], {}
}

@(private)
decode_landing :: proc(c: ^Decode_Ctx, root: yaml.Node_Id) -> (Library_Landing, Load_Error) {
	landing: Library_Landing
	node := map_val_id(c, root, "landing")
	if node == yaml.NO_NODE {
		return landing, {}
	}
	landing_map, merr := as_map_node(c, node, "expected 'landing' mapping")
	if len(merr.message) > 0 {
		return landing, merr
	}
	err: Load_Error
	landing.headline, err = map_string(c, landing_map, "headline")
	if len(err.message) > 0 {
		return landing, err
	}
	landing.text, err = map_string(c, landing_map, "text")
	if len(err.message) > 0 {
		return landing, err
	}
	landing.code, err = map_string(c, landing_map, "code")
	if len(err.message) > 0 {
		return landing, err
	}
	landing.drawing, err = map_string(c, landing_map, "drawing")
	if len(err.message) > 0 {
		return landing, err
	}
	if numbers_node := map_val_id(c, landing_map, "numbers"); numbers_node != yaml.NO_NODE {
		landing.numbers, err = decode_landing_numbers(c, numbers_node)
		if len(err.message) > 0 {
			return landing, err
		}
	}
	landing.does, err = map_string_seq(c, landing_map, "does")
	if len(err.message) > 0 {
		return landing, err
	}
	landing.does_not, err = map_string_seq(c, landing_map, "does_not")
	if len(err.message) > 0 {
		return landing, err
	}
	return landing, {}
}

@(private)
decode_menu_pages :: proc(c: ^Decode_Ctx, node: yaml.Node_Id) -> ([]string, Load_Error) {
	seq, serr := as_seq_node(c, node, "expected menu 'pages' sequence")
	if len(serr.message) > 0 {
		return nil, serr
	}
	out: [dynamic]string
	out.allocator = c.alloc
	for ch := yaml.first_child(c.t, seq); ch != yaml.NO_NODE; ch = yaml.next_sibling(c.t, ch) {
		item := resolve_node(c.t, ch)
		if item == yaml.NO_NODE {
			return nil, ctx_error(c, item, "expected menu page path")
		}
		kind := yaml.node_kind(c.t, item)
		if kind == .Scalar {
			append(&out, clone_arena_string(yaml.val_text(c.t, item), c.alloc))
			continue
		}
		if kind == .Map {
			entry := ""
			err: Load_Error
			entry, err = map_string(c, item, "file")
			if len(err.message) > 0 {
				return nil, err
			}
			if len(entry) == 0 {
				entry, err = map_string(c, item, "key")
				if len(err.message) > 0 {
					return nil, err
				}
			}
			append(&out, entry)
			continue
		}
		return nil, ctx_error(c, item, "expected menu page path")
	}
	return out[:], {}
}

@(private)
decode_library_menu :: proc(c: ^Decode_Ctx, root: yaml.Node_Id) -> ([]Library_Menu_Draft, Load_Error) {
	node := map_val_id(c, root, "menu")
	if node == yaml.NO_NODE {
		return nil, {}
	}
	seq, serr := as_seq_node(c, node, "expected 'menu' sequence")
	if len(serr.message) > 0 {
		return nil, serr
	}
	out: [dynamic]Library_Menu_Draft
	out.allocator = c.alloc
	for ch := yaml.first_child(c.t, seq); ch != yaml.NO_NODE; ch = yaml.next_sibling(c.t, ch) {
		item := resolve_node(c.t, ch)
		item_map, merr := as_map_node(c, item, "expected menu section mapping")
		if len(merr.message) > 0 {
			return nil, merr
		}
		draft: Library_Menu_Draft
		err: Load_Error
		draft.title, err = map_string(c, item_map, "title")
		if len(err.message) > 0 {
			return nil, err
		}
		if pages_node := map_val_id(c, item_map, "pages"); pages_node != yaml.NO_NODE {
			draft.pages, err = decode_menu_pages(c, pages_node)
			if len(err.message) > 0 {
				return nil, err
			}
		}
		append(&out, draft)
	}
	return out[:], {}
}

@(private)
decode_library_site :: proc(c: ^Decode_Ctx, root: yaml.Node_Id) -> (Library_Draft, Load_Error) {
	draft: Library_Draft
	err: Load_Error
	draft.id, err = map_string(c, root, "id")
	if len(err.message) > 0 {
		return draft, err
	}
	draft.name, err = map_string(c, root, "name")
	if len(err.message) > 0 {
		return draft, err
	}
	draft.tagline, err = map_string(c, root, "tagline")
	if len(err.message) > 0 {
		return draft, err
	}
	draft.accent, err = map_string(c, root, "accent")
	if len(err.message) > 0 {
		return draft, err
	}
	draft.packages, err = map_string_seq(c, root, "packages")
	if len(err.message) > 0 {
		return draft, err
	}
	draft.landing, err = decode_landing(c, root)
	if len(err.message) > 0 {
		return draft, err
	}
	draft.menu, err = decode_library_menu(c, root)
	if len(err.message) > 0 {
		return draft, err
	}
	return draft, {}
}

@(private)
entry_folder :: proc(entry: string) -> string {
	if cut := strings.last_index_byte(entry, '/'); cut >= 0 {
		return entry[:cut]
	}
	return ""
}

@(private)
collect_unlisted_library_files :: proc(
	content_dir: string,
	lib_id: string,
	menu_entries: []string,
	alloc: runtime.Allocator,
	err_alloc: runtime.Allocator,
) -> ([]string, Load_Error) {
	lib_dir, jerr := filepath.join({content_dir, lib_id}, alloc)
	if jerr != nil {
		return nil, make_load_error(content_dir, 0, 0, "cannot build library directory path", err_alloc)
	}
	if !os.exists(lib_dir) {
		return nil, {}
	}
	absolute, aerr := os.get_absolute_path(lib_dir, alloc)
	if aerr != nil {
		return nil, make_load_error(lib_dir, 0, 0, "cannot resolve library directory", err_alloc)
	}
	out: [dynamic]string
	out.allocator = alloc
	walker := os.walker_create(absolute)
	defer os.walker_destroy(&walker)
	for info in os.walker_walk(&walker) {
		if _, walk_err := os.walker_error(&walker); walk_err != nil {
			return nil, make_load_error(lib_dir, 0, 0, "cannot walk library files", err_alloc)
		}
		if info.type != .Regular {
			continue
		}
		relative_raw := strings.trim_left(info.fullpath[len(absolute):], "/\\")
		relative, _ := strings.replace_all(relative_raw, "\\", "/", alloc)
		if relative == "site.yaml" || relative == "reference.yaml" || strings.has_prefix(relative, "reference/") {
			continue
		}
		if !strings.has_suffix(relative, ".yaml") {
			continue
		}
		stem := relative[:len(relative) - len(".yaml")]
		listed := false
		for entry in menu_entries {
			if entry == stem {
				listed = true
				break
			}
		}
		if !listed {
			append(&out, fmt.aprintf("%s/%s", lib_id, relative, allocator = alloc))
		}
	}
	if _, walk_err := os.walker_error(&walker); walk_err != nil {
		return nil, make_load_error(lib_dir, 0, 0, "cannot walk library files", err_alloc)
	}
	slice.sort(out[:])
	return out[:], {}
}

@(private)
load_one_library :: proc(
	content_dir: string,
	lib_id: string,
	alloc: runtime.Allocator,
	err_alloc: runtime.Allocator,
) -> (lib: Library, missing: []string, unlisted: []string, err: Load_Error) {
	path, jerr := filepath.join({content_dir, lib_id, "site.yaml"}, alloc)
	if jerr != nil {
		return {}, nil, nil, make_load_error(content_dir, 0, 0, "cannot build site.yaml path", err_alloc)
	}
	data, tree, perr := parse_yaml_file(path, err_alloc)
	if len(perr.message) > 0 {
		return {}, nil, nil, perr
	}
	defer delete(data, context.allocator)
	defer yaml.tree_destroy(&tree)
	c := Decode_Ctx{t = &tree, file = path, alloc = alloc, err_alloc = err_alloc}
	root, rerr := root_map_node(&c)
	if len(rerr.message) > 0 {
		return {}, nil, nil, rerr
	}
	draft, derr := decode_library_site(&c, root)
	if len(derr.message) > 0 {
		return {}, nil, nil, derr
	}
	lib = Library{
		id       = draft.id,
		name     = draft.name,
		tagline  = draft.tagline,
		accent   = draft.accent,
		packages = draft.packages,
		landing  = draft.landing,
	}
	if len(lib.id) == 0 {
		lib.id = clone_arena_string(lib_id, alloc)
	}
	missing_out: [dynamic]string
	missing_out.allocator = alloc
	all_entries: [dynamic]string
	all_entries.allocator = alloc
	sections := make([]Section, len(draft.menu), alloc)
	for menu_draft, si in draft.menu {
		section_id := fmt.aprintf("%s-%s", lib.id, slugify(menu_draft.title, alloc), allocator = alloc)
		pages: [dynamic]Page
		pages.allocator = alloc
		for entry in menu_draft.pages {
			append(&all_entries, entry)
			entry_path, eerr := filepath.join({content_dir, lib.id, fmt.aprintf("%s.yaml", entry, allocator = alloc)}, alloc)
			if eerr != nil {
				return {}, nil, nil, make_load_error(content_dir, 0, 0, "cannot build menu page path", err_alloc)
			}
			if !os.exists(entry_path) {
				append(&missing_out, fmt.aprintf("%s/%s.yaml", lib.id, entry, allocator = alloc))
				continue
			}
			page, page_err := load_page_file(content_dir, entry, "", entry_folder(entry), lib.id, lib.id, menu_draft.title, alloc, err_alloc)
			if len(page_err.message) > 0 {
				return {}, nil, nil, page_err
			}
			append(&pages, page)
		}
		sections[si] = Section{id = section_id, title = menu_draft.title, pages = pages[:]}
	}
	lib.sections = sections
	unlisted_out, uerr := collect_unlisted_library_files(content_dir, lib.id, all_entries[:], alloc, err_alloc)
	if len(uerr.message) > 0 {
		return {}, nil, nil, uerr
	}
	slice.sort(missing_out[:])
	return lib, missing_out[:], unlisted_out, {}
}

// fill_library_site_packages resolves each site.yaml package to a spec, synthesizing site-only ones.
fill_library_site_packages :: proc(cat: ^Catalog, alloc: runtime.Allocator) {
	for li in 0 ..< len(cat.libraries) {
		lib := &cat.libraries[li]
		specs: [dynamic]Package_Spec
		specs.allocator = alloc
		for imported in lib.packages {
			if pkg, _, found := find_package(cat, imported); found {
				append(&specs, pkg^)
				continue
			}
			rel := strings.trim_prefix(imported, "onaz:")
			name := rel
			if cut := strings.last_index_byte(rel, '/'); cut >= 0 {
				name = rel[cut + 1:]
			}
			path := fmt.aprintf("lib/%s", rel, allocator = alloc)
			append(&specs, Package_Spec{import_path = imported, name = name, path = path, status = "stable"})
		}
		lib.site_packages = specs[:]
	}
}

@(private)
load_libraries :: proc(
	content_dir: string,
	ids: []string,
	alloc: runtime.Allocator,
	err_alloc: runtime.Allocator,
) -> (libraries: []Library, missing: []string, unlisted: []string, err: Load_Error) {
	out: [dynamic]Library
	out.allocator = alloc
	missing_out: [dynamic]string
	missing_out.allocator = alloc
	unlisted_out: [dynamic]string
	unlisted_out.allocator = alloc
	for lib_id in ids {
		lib, lib_missing, lib_unlisted, lerr := load_one_library(content_dir, lib_id, alloc, err_alloc)
		if len(lerr.message) > 0 {
			return nil, nil, nil, lerr
		}
		append(&out, lib)
		for entry in lib_missing {
			append(&missing_out, entry)
		}
		for entry in lib_unlisted {
			append(&unlisted_out, entry)
		}
	}
	slice.sort(missing_out[:])
	slice.sort(unlisted_out[:])
	return out[:], missing_out[:], unlisted_out[:], {}
}
