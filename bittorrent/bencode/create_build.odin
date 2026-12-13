package bencode

// Final assembly for create_torrent: build the info/root value trees
// from the builder's hash results and encode them canonically. Every
// string and byte slice placed in the trees is an owned clone; the
// whole tree is freed with value_destroy after encoding.

import "core:mem"
import "core:slice"
import "core:strings"

owned_bytes_copy :: proc(data: []u8, allocator: mem.Allocator) -> ([]u8, bool) {
	if len(data) == 0 {
		return nil, true
	}
	out := make([]u8, len(data), allocator)
	copy(out, data)
	return out, true
}

str_value_owned :: proc(s: string, allocator: mem.Allocator) -> (Value, bool) {
	data, ok := owned_bytes_copy(transmute([]u8)s, allocator)
	if !ok {
		return nil, false
	}
	return Value(data), true
}

bytes_value_owned :: proc(data: []u8, allocator: mem.Allocator) -> (Value, bool) {
	copied, ok := owned_bytes_copy(data, allocator)
	if !ok {
		return nil, false
	}
	return Value(copied), true
}

// append_entry_owned takes ownership of val in all cases: on failure
// val is destroyed here and false is returned.
append_entry_owned :: proc(entries: ^[dynamic]Dict_Entry, key: []u8, val: Value, allocator: mem.Allocator) -> bool {
	key_copy, kok := owned_bytes_copy(key, allocator)
	if !kok {
		value_destroy(val, allocator)
		return false
	}
	_, aerr := append(entries, Dict_Entry{key = key_copy, value = val})
	if aerr != nil {
		if len(key_copy) > 0 {
			delete(key_copy, allocator)
		}
		value_destroy(val, allocator)
		return false
	}
	return true
}

append_str_entry :: proc(entries: ^[dynamic]Dict_Entry, key: string, s: string, allocator: mem.Allocator) -> bool {
	val, vok := str_value_owned(s, allocator)
	if !vok {
		return false
	}
	return append_entry_owned(entries, transmute([]u8)key, val, allocator)
}

append_int_entry :: proc(entries: ^[dynamic]Dict_Entry, key: string, v: i64, allocator: mem.Allocator) -> bool {
	return append_entry_owned(entries, transmute([]u8)key, Value(v), allocator)
}

destroy_entry_list :: proc(entries: [dynamic]Dict_Entry, allocator: mem.Allocator) {
	for entry in entries {
		if len(entry.key) > 0 {
			delete(entry.key, allocator)
		}
		value_destroy(entry.value, allocator)
	}
	delete(entries)
}

dict_value_of :: proc(entries: [dynamic]Dict_Entry) -> Value {
	return Value(Dict{entries = entries[:], raw = nil})
}

list_value_of :: proc(items: [dynamic]Value) -> Value {
	return Value(List{items = items[:], raw = nil})
}

make_leaf_dict :: proc(b: ^Create_Torrent_Builder, file_index: int) -> (Value, bool) {
	entries := make([dynamic]Dict_Entry, b.allocator)
	ok := append_int_entry(&entries, "length", i64(b.files[file_index].length), b.allocator)
	if ok && b.file_has_root[file_index] {
		root_bytes: [32]u8
		root_bytes = b.file_roots[file_index]
		val, vok := bytes_value_owned(root_bytes[:], b.allocator)
		ok = vok && append_entry_owned(&entries, transmute([]u8)string("pieces root"), val, b.allocator)
	}
	if !ok {
		destroy_entry_list(entries, b.allocator)
		return nil, false
	}
	return dict_value_of(entries), true
}

create_tree_item :: struct {
	index: int,
	path:  []string,
}

create_tree_item_less :: proc(a, b: create_tree_item) -> bool {
	return compare_paths(a.path, b.path) < 0
}

// make_leaf_node wraps a leaf dict as the "" entry of a file node.
make_leaf_node :: proc(b: ^Create_Torrent_Builder, file_index: int) -> (Value, bool) {
	leaf, lok := make_leaf_dict(b, file_index)
	if !lok {
		return nil, false
	}
	inner := make([dynamic]Dict_Entry, b.allocator)
	if !append_entry_owned(&inner, transmute([]u8)string(""), leaf, b.allocator) {
		return nil, false
	}
	return dict_value_of(inner), true
}

build_tree_level :: proc(b: ^Create_Torrent_Builder, items: []create_tree_item, lo: int, hi: int, depth: int) -> (Value, bool) {
	entries := make([dynamic]Dict_Entry, b.allocator)
	i := lo
	for i < hi {
		comp := items[i].path[depth]
		j := i
		for j < hi && items[j].path[depth] == comp {
			j += 1
		}
		child: Value
		child_ok := false
		if len(items[i].path) == depth + 1 {
			child, child_ok = make_leaf_node(b, items[i].index)
		} else {
			child, child_ok = build_tree_level(b, items, i, j, depth + 1)
		}
		if !child_ok || !append_entry_owned(&entries, transmute([]u8)comp, child, b.allocator) {
			destroy_entry_list(entries, b.allocator)
			return nil, false
		}
		i = j
	}
	return dict_value_of(entries), true
}

build_file_tree_value :: proc(b: ^Create_Torrent_Builder) -> (Value, bool) {
	if len(b.files) == 1 {
		node_val, lok := make_leaf_node(b, 0)
		if !lok {
			return nil, false
		}
		wrapped := make([dynamic]Dict_Entry, b.allocator)
		if !append_entry_owned(&wrapped, transmute([]u8)b.name, node_val, b.allocator) {
			return nil, false
		}
		return dict_value_of(wrapped), true
	}
	items := make([]create_tree_item, len(b.files), b.allocator)
	for i in 0 ..< len(b.files) {
		items[i] = create_tree_item{index = i, path = b.files[i].path}
	}
	defer delete(items, b.allocator)
	slice.sort_by(items, create_tree_item_less)
	return build_tree_level(b, items, 0, len(items), 0)
}

make_path_list :: proc(path: []string, allocator: mem.Allocator) -> (Value, bool) {
	items := make([dynamic]Value, allocator)
	for comp in path {
		val, vok := str_value_owned(comp, allocator)
		if !vok {
			for item in items {
				value_destroy(item, allocator)
			}
			delete(items)
			return nil, false
		}
		if _, aerr := append(&items, val); aerr != nil {
			value_destroy(val, allocator)
			for item in items {
				value_destroy(item, allocator)
			}
			delete(items)
			return nil, false
		}
	}
	return list_value_of(items), true
}

make_pad_entry :: proc(pad_len: u64, allocator: mem.Allocator) -> (Value, bool) {
	entries := make([dynamic]Dict_Entry, allocator)
	ok := append_str_entry(&entries, "attr", "p", allocator)
	digits: [20]u8
	if ok {
		ok = append_int_entry(&entries, "length", i64(pad_len), allocator)
	}
	if ok {
		path_val, pok := make_path_list([]string{".pad", u64_to_string(pad_len, &digits)}, allocator)
		ok = pok && append_entry_owned(&entries, transmute([]u8)string("path"), path_val, allocator)
	}
	if !ok {
		destroy_entry_list(entries, allocator)
		return nil, false
	}
	return dict_value_of(entries), true
}

build_files_list_value :: proc(b: ^Create_Torrent_Builder) -> (Value, bool) {
	items := make([dynamic]Value, b.allocator)
	cleanup := proc(items: [dynamic]Value, allocator: mem.Allocator) {
		for item in items {
			value_destroy(item, allocator)
		}
		delete(items)
	}
	for i in 0 ..< len(b.files) {
		if i > 0 && b.pads[i - 1] > 0 {
			pad_val, pok := make_pad_entry(b.pads[i - 1], b.allocator)
			if !pok {
				cleanup(items, b.allocator)
				return nil, false
			}
			if _, aerr := append(&items, pad_val); aerr != nil {
				value_destroy(pad_val, b.allocator)
				cleanup(items, b.allocator)
				return nil, false
			}
		}
		entries := make([dynamic]Dict_Entry, b.allocator)
		ok := append_int_entry(&entries, "length", i64(b.files[i].length), b.allocator)
		if ok {
			path_val, pok := make_path_list(b.files[i].path, b.allocator)
			ok = pok && append_entry_owned(&entries, transmute([]u8)string("path"), path_val, b.allocator)
		}
		if !ok {
			cleanup(items, b.allocator)
			return nil, false
		}
		file_val := dict_value_of(entries)
		if _, aerr := append(&items, file_val); aerr != nil {
			value_destroy(file_val, b.allocator)
			cleanup(items, b.allocator)
			return nil, false
		}
	}
	return list_value_of(items), true
}

flatten_v1_pieces :: proc(b: ^Create_Torrent_Builder) -> ([]u8, bool) {
	out := make([]u8, len(b.v1_pieces) * 20, b.allocator)
	for i in 0 ..< len(b.v1_pieces) {
		piece := b.v1_pieces[i]
		copy(out[i * 20:(i + 1) * 20], piece[:])
	}
	return out, true
}

build_piece_layers_value :: proc(b: ^Create_Torrent_Builder) -> (Value, bool) {
	entries := make([dynamic]Dict_Entry, b.allocator)
	for i in 0 ..< len(b.files) {
		if b.files[i].length <= u64(b.piece_length) {
			continue
		}
		root := b.file_roots[i]
		duplicate := false
		for j in 0 ..< i {
			if b.files[j].length > u64(b.piece_length) && b.file_roots[j] == root {
				duplicate = true
				break
			}
		}
		if duplicate {
			continue
		}
		layer := b.file_layers[i]
		flat := make([]u8, len(layer) * 32, b.allocator)
		for k in 0 ..< len(layer) {
			piece := layer[k]
			copy(flat[k * 32:(k + 1) * 32], piece[:])
		}
		if !append_entry_owned(&entries, root[:], Value(flat), b.allocator) {
			destroy_entry_list(entries, b.allocator)
			return nil, false
		}
	}
	return dict_value_of(entries), true
}

cleaned_urltiers_value :: proc(tiers: [][]string, allocator: mem.Allocator) -> (Value, string, bool) {
	outer := make([dynamic]Value, allocator)
	first := ""
	ok := true
	for tier in tiers {
		inner := make([dynamic]Value, allocator)
		for url in tier {
			cleaned := strings.trim_space(url)
			if cleaned == "" || len(cleaned) > MAX_TEXT_RUNES {
				continue
			}
			val, vok := str_value_owned(cleaned, allocator)
			if !vok {
				ok = false
				break
			}
			if first == "" {
				first = cleaned
			}
			if _, aerr := append(&inner, val); aerr != nil {
				value_destroy(val, allocator)
				ok = false
				break
			}
		}
		if !ok {
			for item in inner {
				value_destroy(item, allocator)
			}
			delete(inner)
			break
		}
		if len(inner) > 0 {
			if _, aerr := append(&outer, list_value_of(inner)); aerr != nil {
				for item in inner {
					value_destroy(item, allocator)
				}
				delete(inner)
				ok = false
				break
			}
		} else {
			delete(inner)
		}
	}
	if !ok {
		for item in outer {
			value_destroy(item, allocator)
		}
		delete(outer)
		return nil, "", false
	}
	if len(outer) == 0 {
		delete(outer)
		return nil, "", true
	}
	return list_value_of(outer), first, true
}

build_info_value :: proc(b: ^Create_Torrent_Builder) -> (Value, bool) {
	alloc := b.allocator
	entries := make([dynamic]Dict_Entry, alloc)
	ok := append_str_entry(&entries, "name", b.name, alloc)
	if ok {
		ok = append_int_entry(&entries, "piece length", i64(b.piece_length), alloc)
	}
	if ok && b.opts.version != .V1 {
		ok = append_int_entry(&entries, "meta version", 2, alloc)
	}
	if ok && b.opts.version != .V1 {
		tree_val, tok := build_file_tree_value(b)
		ok = tok && append_entry_owned(&entries, transmute([]u8)string("file tree"), tree_val, alloc)
	}
	if ok && b.opts.version != .V2 {
		flat, fok := flatten_v1_pieces(b)
		ok = fok && append_entry_owned(&entries, transmute([]u8)string("pieces"), Value(flat), alloc)
	}
	if ok && b.opts.version != .V2 {
		if len(b.files) == 1 {
			ok = append_int_entry(&entries, "length", i64(b.files[0].length), alloc)
		} else {
			files_val, fok2 := build_files_list_value(b)
			ok = fok2 && append_entry_owned(&entries, transmute([]u8)string("files"), files_val, alloc)
		}
	}
	if ok && b.opts.private {
		ok = append_int_entry(&entries, "private", 1, alloc)
	}
	if !ok {
		destroy_entry_list(entries, alloc)
		return nil, false
	}
	return dict_value_of(entries), true
}

build_torrent_bytes :: proc(b: ^Create_Torrent_Builder) -> ([]u8, Create_Error) {
	alloc := b.allocator
	root_entries := make([dynamic]Dict_Entry, alloc)
	cleanup := proc(entries: [dynamic]Dict_Entry, allocator: mem.Allocator) {
		destroy_entry_list(entries, allocator)
	}
	info_val, iok := build_info_value(b)
	if !iok || !append_entry_owned(&root_entries, transmute([]u8)string("info"), info_val, alloc) {
		cleanup(root_entries, alloc)
		return nil, make_create_error(.Out_Of_Memory, "")
	}
	if b.opts.version != .V1 {
		layers_val, lok := build_piece_layers_value(b)
		if !lok || !append_entry_owned(&root_entries, transmute([]u8)string("piece layers"), layers_val, alloc) {
			cleanup(root_entries, alloc)
			return nil, make_create_error(.Out_Of_Memory, "")
		}
	}
	tiers_val, first_url, tok := cleaned_urltiers_value(b.opts.trackers, alloc)
	if !tok {
		cleanup(root_entries, alloc)
		return nil, make_create_error(.Out_Of_Memory, "")
	}
	if tiers_val != nil {
		if !append_entry_owned(&root_entries, transmute([]u8)string("announce-list"), tiers_val, alloc) ||
		   !append_str_entry(&root_entries, "announce", first_url, alloc) {
			cleanup(root_entries, alloc)
			return nil, make_create_error(.Out_Of_Memory, "")
		}
	}
	if len(b.opts.web_seeds) > 0 {
		flat := make([dynamic]string, alloc)
		for seed in b.opts.web_seeds {
			cleaned := strings.trim_space(seed)
			if cleaned != "" {
				_ = append(&flat, cleaned)
			}
		}
		if len(flat) == 1 {
			seed_ok := append_str_entry(&root_entries, "url-list", flat[0], alloc)
			delete(flat)
			if !seed_ok {
				cleanup(root_entries, alloc)
				return nil, make_create_error(.Out_Of_Memory, "")
			}
		} else if len(flat) > 1 {
			list_val, lok2 := make_path_list(flat[:], alloc)
			delete(flat)
			if !lok2 || !append_entry_owned(&root_entries, transmute([]u8)string("url-list"), list_val, alloc) {
				cleanup(root_entries, alloc)
				return nil, make_create_error(.Out_Of_Memory, "")
			}
		} else {
			delete(flat)
		}
	}
	if strings.trim_space(b.opts.comment) != "" {
		if !append_str_entry(&root_entries, "comment", strings.trim_space(b.opts.comment), alloc) {
			cleanup(root_entries, alloc)
			return nil, make_create_error(.Out_Of_Memory, "")
		}
	}
	if strings.trim_space(b.opts.created_by) != "" {
		if !append_str_entry(&root_entries, "created by", strings.trim_space(b.opts.created_by), alloc) {
			cleanup(root_entries, alloc)
			return nil, make_create_error(.Out_Of_Memory, "")
		}
	}
	if date, has_date := b.opts.creation_date.(i64); has_date {
		if !append_int_entry(&root_entries, "creation date", date, alloc) {
			cleanup(root_entries, alloc)
			return nil, make_create_error(.Out_Of_Memory, "")
		}
	}
	root_val := dict_value_of(root_entries)
	out, eerr := encode(root_val, alloc)
	value_destroy(root_val, alloc)
	if eerr.kind != .None {
		if eerr.kind == .Too_Deep {
			return nil, make_create_error(.Invalid, "file path")
		}
		return nil, make_create_error(.Out_Of_Memory, "")
	}
	return out, Create_Error{}
}