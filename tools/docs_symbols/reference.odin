// Load reference.yaml facts and checked-package lists.
package docs_symbols

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import yaml "onaz:encoding/yaml"

@(private)
resolve_ref_node :: proc(t: ^yaml.Tree, id: yaml.Node_Id) -> yaml.Node_Id {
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
ref_map_val :: proc(t: ^yaml.Tree, map_id: yaml.Node_Id, key: string) -> yaml.Node_Id {
	resolved := resolve_ref_node(t, map_id)
	if resolved == yaml.NO_NODE || yaml.node_kind(t, resolved) != .Map {
		return yaml.NO_NODE
	}
	entry := yaml.find_key(t, resolved, key)
	if entry == yaml.NO_NODE {
		return yaml.NO_NODE
	}
	return resolve_ref_node(t, entry)
}

@(private)
ref_string :: proc(t: ^yaml.Tree, node: yaml.Node_Id) -> string {
	resolved := resolve_ref_node(t, node)
	if resolved == yaml.NO_NODE || yaml.node_kind(t, resolved) != .Scalar {
		return ""
	}
	return yaml.val_text(t, resolved)
}

@(private)
ref_map_string :: proc(t: ^yaml.Tree, map_id: yaml.Node_Id, key: string, alloc: runtime.Allocator) -> string {
	return clone_text(ref_string(t, ref_map_val(t, map_id, key)), alloc)
}

@(private)
ref_string_seq :: proc(t: ^yaml.Tree, node: yaml.Node_Id, alloc: runtime.Allocator) -> ([]string, bool) {
	resolved := resolve_ref_node(t, node)
	if resolved == yaml.NO_NODE {
		return nil, true
	}
	if yaml.node_kind(t, resolved) != .Seq {
		return nil, false
	}
	out: [dynamic]string
	out.allocator = alloc
	for ch := yaml.first_child(t, resolved); ch != yaml.NO_NODE; ch = yaml.next_sibling(t, ch) {
		item := resolve_ref_node(t, ch)
		if yaml.node_kind(t, item) == .Scalar {
			append(&out, clone_text(yaml.val_text(t, item), alloc))
		} else if yaml.node_kind(t, item) == .Null {
			append(&out, "")
		} else {
			return nil, false
		}
	}
	return out[:], true
}

@(private)
parse_yaml_at :: proc(path: string, err_alloc: runtime.Allocator) -> (raw: []byte, tree: yaml.Tree, errs: []string) {
	data, rerr := os.read_entire_file(path, err_alloc)
	if rerr != nil {
		return nil, {}, one_error(fmt.aprintf("%s: cannot read file", path, allocator = err_alloc), err_alloc)
	}
	parsed, yerr := yaml.parse(string(data), yaml.OPTS_DEFAULT, err_alloc)
	if yerr.code != .None {
		delete(data, err_alloc)
		return nil, {}, one_error(fmt.aprintf("%s:%d:%d: %s", path, yerr.line, yerr.col, yaml.error_string(yerr.code), allocator = err_alloc), err_alloc)
	}
	if yaml.doc_count(&parsed) < 1 {
		yaml.tree_destroy(&parsed)
		delete(data, err_alloc)
		return nil, {}, one_error(fmt.aprintf("%s: empty YAML document", path, allocator = err_alloc), err_alloc)
	}
	return data, parsed, nil
}

@(private)
ref_root_map :: proc(t: ^yaml.Tree) -> yaml.Node_Id {
	root := resolve_ref_node(t, yaml.doc_root(t, 0))
	if root == yaml.NO_NODE || yaml.node_kind(t, root) != .Map {
		return yaml.NO_NODE
	}
	return root
}

// normalize_package_ref turns onaz:x, x or lib/x into a relative package path.
normalize_package_ref :: proc(text: string) -> string {
	trimmed := strings.trim_space(text)
	trimmed = strings.trim_prefix(trimmed, "onaz:")
	trimmed = strings.trim_prefix(trimmed, "lib/")
	return strings.trim(trimmed, "/")
}

// slug_for_group lowercases a group title into a group id.
slug_for_group :: proc(title: string, alloc: runtime.Allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, alloc)
	for c in title {
		switch {
		case c >= 'A' && c <= 'Z':
			strings.write_rune(&b, c + ('a' - 'A'))
		case (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-':
			strings.write_rune(&b, c)
		case c == ' ':
			strings.write_byte(&b, '-')
		}
	}
	text := strings.to_string(b)
	if len(text) == 0 {
		return clone_text(title, alloc)
	}
	return text
}

// load_reference_file parses one reference.yaml file.
load_reference_file :: proc(path: string, alloc: runtime.Allocator) -> (ref: Reference, errs: []string) {
	raw, tree, perrs := parse_yaml_at(path, alloc)
	if len(perrs) > 0 {
		return {}, perrs
	}
	defer delete(raw, alloc)
	defer yaml.tree_destroy(&tree)
	root := ref_root_map(&tree)
	if root == yaml.NO_NODE {
		return {}, one_error(fmt.aprintf("%s: expected mapping at document root", path, allocator = alloc), alloc)
	}
	err_list: [dynamic]string
	err_list.allocator = alloc
	ref.package_path = normalize_package_ref(ref_map_string(&tree, root, "package", alloc))
	groups_node := ref_map_val(&tree, root, "groups")
	if groups_node != yaml.NO_NODE {
		if yaml.node_kind(&tree, groups_node) != .Seq {
			append(&err_list, fmt.aprintf("%s: expected 'groups' sequence", path, allocator = alloc))
		} else {
			groups: [dynamic]Ref_Group
			groups.allocator = alloc
			for ch := yaml.first_child(&tree, groups_node); ch != yaml.NO_NODE; ch = yaml.next_sibling(&tree, ch) {
				item := resolve_ref_node(&tree, ch)
				if yaml.node_kind(&tree, item) != .Map {
					append(&err_list, fmt.aprintf("%s: expected group mapping", path, allocator = alloc))
					continue
				}
				title := ref_map_string(&tree, item, "title", alloc)
				names, ok := ref_string_seq(&tree, ref_map_val(&tree, item, "names"), alloc)
				if !ok {
					append(&err_list, fmt.aprintf("%s: expected group names sequence", path, allocator = alloc))
					continue
				}
				id := slug_for_group(title, alloc)
				append(&groups, Ref_Group{id = id, title = title, names = names})
			}
			ref.groups = groups[:]
		}
	}
	if names, ok := ref_string_seq(&tree, ref_map_val(&tree, root, "advanced"), alloc); ok {
		ref.advanced = names
	} else {
		append(&err_list, fmt.aprintf("%s: expected 'advanced' sequence", path, allocator = alloc))
	}
	if names, ok := ref_string_seq(&tree, ref_map_val(&tree, root, "internal"), alloc); ok {
		ref.internal = names
	} else {
		append(&err_list, fmt.aprintf("%s: expected 'internal' sequence", path, allocator = alloc))
	}
	symbols_node := ref_map_val(&tree, root, "symbols")
	if symbols_node != yaml.NO_NODE {
		if yaml.node_kind(&tree, symbols_node) != .Map {
			append(&err_list, fmt.aprintf("%s: expected 'symbols' mapping", path, allocator = alloc))
		} else {
			extras: [dynamic]Ref_Extra
			extras.allocator = alloc
			for ch := yaml.first_child(&tree, symbols_node); ch != yaml.NO_NODE; ch = yaml.next_sibling(&tree, ch) {
				name := clone_text(yaml.key_text(&tree, ch), alloc)
				value_id := resolve_ref_node(&tree, ch)
				extra := Ref_Extra{name = name}
				if value_id != yaml.NO_NODE && yaml.node_kind(&tree, value_id) == .Map {
					extra.use_text = ref_map_string(&tree, value_id, "use", alloc)
					if trap_id := ref_map_val(&tree, value_id, "trap"); trap_id != yaml.NO_NODE && yaml.node_kind(&tree, trap_id) == .Map {
						extra.trap_wrong = ref_map_string(&tree, trap_id, "wrong", alloc)
						extra.trap_right = ref_map_string(&tree, trap_id, "right", alloc)
						extra.trap_why = ref_map_string(&tree, trap_id, "why", alloc)
						extra.has_trap = len(extra.trap_wrong) > 0 || len(extra.trap_right) > 0 || len(extra.trap_why) > 0
					}
				}
				append(&extras, extra)
			}
			ref.extras = extras[:]
		}
	}
	return ref, err_list[:]
}

// load_checked_list parses symbols-checked.yaml into package paths.
load_checked_list :: proc(path: string, alloc: runtime.Allocator) -> (packages: []string, errs: []string) {
	raw, tree, perrs := parse_yaml_at(path, alloc)
	if len(perrs) > 0 {
		return nil, perrs
	}
	defer delete(raw, alloc)
	defer yaml.tree_destroy(&tree)
	root := resolve_ref_node(&tree, yaml.doc_root(&tree, 0))
	if root == yaml.NO_NODE {
		return nil, one_error(fmt.aprintf("%s: empty YAML document", path, allocator = alloc), alloc)
	}
	if yaml.node_kind(&tree, root) == .Seq {
		names, ok := ref_string_seq(&tree, root, alloc)
		if !ok {
			return nil, one_error(fmt.aprintf("%s: expected sequence of package names", path, allocator = alloc), alloc)
		}
		out := make([]string, len(names), alloc)
		for name, idx in names {
			out[idx] = clone_text(normalize_package_ref(name), alloc)
		}
		return out, nil
	}
	if yaml.node_kind(&tree, root) != .Map {
		return nil, one_error(fmt.aprintf("%s: expected mapping at document root", path, allocator = alloc), alloc)
	}
	names, ok := ref_string_seq(&tree, ref_map_val(&tree, root, "packages"), alloc)
	if !ok {
		return nil, one_error(fmt.aprintf("%s: expected 'packages' sequence", path, allocator = alloc), alloc)
	}
	out := make([]string, len(names), alloc)
	for name, idx in names {
		out[idx] = clone_text(normalize_package_ref(name), alloc)
	}
	return out, nil
}

@(private)
group_index_of :: proc(groups: []Symbol_Group, id: string) -> int {
	for group, idx in groups {
		if group.id == id {
			return idx
		}
	}
	return -1
}

// apply_reference validates a reference against a package and assigns groups.
apply_reference :: proc(pkg: ^Package_Symbols, ref: ^Reference) -> []string {
	if pkg == nil || ref == nil {
		return nil
	}
	alloc := vmem_allocator_of(pkg)
	err_list: [dynamic]string
	err_list.allocator = alloc
	assigned := make(map[string]string, len(pkg.symbols), alloc)
	defer delete(assigned)
	check_name :: proc(pkg: ^Package_Symbols, name: string, where_text: string, errs: ^[dynamic]string, alloc: runtime.Allocator) {
		if _, ok := find_symbol_in_package(pkg, name); !ok {
			append(errs, fmt.aprintf("reference.yaml %s: unknown symbol %q", where_text, name, allocator = alloc))
		}
	}
	for group in ref.groups {
		for name in group.names {
			check_name(pkg, name, "groups", &err_list, alloc)
			if existing, seen := assigned[name]; seen {
				append(&err_list, fmt.aprintf("reference.yaml groups: symbol %q listed twice (%s, %s)", name, existing, group.id, allocator = alloc))
			} else {
				assigned[name] = group.id
			}
		}
	}
	for name in ref.advanced {
		check_name(pkg, name, "advanced", &err_list, alloc)
		if existing, seen := assigned[name]; seen {
			append(&err_list, fmt.aprintf("reference.yaml advanced: symbol %q listed twice (%s, advanced)", name, existing, allocator = alloc))
		} else {
			assigned[name] = "advanced"
		}
	}
	for name in ref.internal {
		check_name(pkg, name, "internal", &err_list, alloc)
		if existing, seen := assigned[name]; seen {
			append(&err_list, fmt.aprintf("reference.yaml internal: symbol %q listed twice (%s, internal)", name, existing, allocator = alloc))
		} else {
			assigned[name] = "internal"
		}
	}
	for extra in ref.extras {
		check_name(pkg, extra.name, "symbols", &err_list, alloc)
	}
	if len(err_list) > 0 {
		return err_list[:]
	}
	groups: [dynamic]Symbol_Group
	groups.allocator = alloc
	for group in ref.groups {
		append(&groups, Symbol_Group{id = clone_text(group.id, alloc), title = clone_text(group.title, alloc)})
	}
	has_main := group_index_of(groups[:], "main") >= 0
	unassigned := 0
	for sym in pkg.symbols {
		if _, seen := assigned[sym.name]; !seen {
			unassigned += 1
		}
	}
	if unassigned > 0 && !has_main {
		main_group := Symbol_Group{id = "main", title = "Main"}
		grown: [dynamic]Symbol_Group
		grown.allocator = alloc
		append(&grown, main_group)
		for group in groups {
			append(&grown, group)
		}
		groups = grown
	}
	if len(ref.advanced) > 0 && group_index_of(groups[:], "advanced") < 0 {
		append(&groups, Symbol_Group{id = "advanced", title = "Advanced"})
	}
	if len(ref.internal) > 0 && group_index_of(groups[:], "internal") < 0 {
		append(&groups, Symbol_Group{id = "internal", title = "Internal"})
	}
	pkg.groups = groups[:]
	pkg.advanced = ref.advanced
	pkg.internal = ref.internal
	for i in 0 ..< len(pkg.symbols) {
		sym := &pkg.symbols[i]
		if group_id, seen := assigned[sym.name]; seen {
			sym.group = group_id
		} else {
			sym.group = "main"
		}
	}
	for extra in ref.extras {
		if sym, ok := find_symbol_in_package(pkg, extra.name); ok {
			if len(extra.use_text) > 0 {
				sym.comment.use_text = extra.use_text
			}
			if extra.has_trap {
				sym.has_trap = true
				sym.trap_wrong = extra.trap_wrong
				sym.trap_right = extra.trap_right
				sym.trap_why = extra.trap_why
			}
		}
	}
	return nil
}

@(private)
vmem_allocator_of :: proc(pkg: ^Package_Symbols) -> runtime.Allocator {
	return package_allocator(pkg)
}
