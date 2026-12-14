// DOM container management (FNV-1a open-addressed table lookup + single-probe
// insertion) and public read/navigation APIs (including dotted `seek`),
// ported from teptris's dom.c and api.c.
package toml

// key_hash computes FNV-1a 64-bit hash for a table key.
@(private, require_results)
key_hash :: proc(key: string) -> u64 {
	h := u64(1469598103934665603)
	for i in 0 ..< len(key) {
		h ~= u64(key[i])
		h *= 1099511628211
	}
	return h
}

@(private, require_results)
dom_new_node :: proc(doc: ^Document, kind: Kind) -> (^Node, bool) {
	n, ok := arena_alloc_node(&doc.arena)
	if !ok {
		return nil, false
	}
	n.kind = kind
	return n, true
}

@(private, require_results)
dom_new_table :: proc(doc: ^Document, flags: Node_Flags = {}) -> (^Node, bool) {
	n, ok := dom_new_node(doc, .Table)
	if ok {
		n.flags = flags
	}
	return n, ok
}

@(private, require_results)
dom_new_array :: proc(doc: ^Document, flags: Node_Flags = {}) -> (^Node, bool) {
	n, ok := dom_new_node(doc, .Array)
	if ok {
		n.flags = flags
	}
	return n, ok
}

@(private)
index_insert :: proc(t: ^Node, entry_idx: u32, h: u64) {
	mask := len(t.index) - 1
	slot := int(h) & mask
	for t.index[slot] != 0 {
		slot = (slot + 1) & mask
	}
	t.index[slot] = entry_idx + 1
}

@(private, require_results)
index_rebuild :: proc(doc: ^Document, t: ^Node, new_cap: int) -> Status {
	idx, ok := arena_alloc_slice(&doc.arena, u32, new_cap)
	if !ok {
		return .Err_Alloc
	}
	t.index = idx
	for i in 0 ..< t.table_len {
		index_insert(t, u32(i), t.entries[i].hash)
	}
	return .Ok
}

// dom_table_probe_slot probes t for key using precomputed hash; if missing,
// slot_out receives the empty hash-index slot (or -1 if index is empty).
@(private, require_results)
dom_table_probe_slot :: proc(t: ^Node, hash: u64, key: string) -> (entry: ^Entry, slot_out: int) {
	if t == nil || t.kind != .Table || len(t.index) == 0 {
		return nil, -1
	}
	mask := len(t.index) - 1
	slot := int(hash) & mask
	for t.index[slot] != 0 {
		ei := int(t.index[slot] - 1)
		e := &t.entries[ei]
		if e.hash == hash && e.key == key {
			return e, -1
		}
		slot = (slot + 1) & mask
	}
	return nil, slot
}

@(private, require_results)
dom_table_find :: proc(t: ^Node, key: string) -> ^Entry {
	if t == nil || t.kind != .Table || len(t.index) == 0 {
		return nil
	}
	h := key_hash(key)
	e, _ := dom_table_probe_slot(t, h, key)
	return e
}

@(private, require_results)
dom_table_insert_slot :: proc(
	doc: ^Document,
	t: ^Node,
	key: string,
	hash: u64,
	value: ^Node,
	slot: int,
) -> Status {
	next_slot := slot
	if (t.table_len + 1) * 10 >= len(t.index) * 7 {
		ncap := len(t.index) * 2 if len(t.index) > 0 else 16
		st := index_rebuild(doc, t, ncap)
		if st != .Ok {
			return st
		}
		next_slot = -1
	}
	if t.table_len == len(t.entries) {
		ncap := len(t.entries) * 2 if len(t.entries) > 0 else 8
		grown, ok := arena_grow_slice(&doc.arena, Entry, t.entries, t.table_len, ncap)
		if !ok {
			return .Err_Alloc
		}
		t.entries = grown
	}
	t.entries[t.table_len] = Entry{key = key, value = value, hash = hash}
	if next_slot >= 0 {
		t.index[next_slot] = u32(t.table_len + 1)
	} else {
		index_insert(t, u32(t.table_len), hash)
	}
	t.table_len += 1
	return .Ok
}

@(private, require_results)
dom_table_insert :: proc(doc: ^Document, t: ^Node, key: string, value: ^Node) -> Status {
	return dom_table_insert_slot(doc, t, key, key_hash(key), value, -1)
}

@(private, require_results)
dom_array_push :: proc(doc: ^Document, arr, value: ^Node) -> Status {
	if arr.array_len == len(arr.items) {
		ncap := len(arr.items) * 2 if len(arr.items) > 0 else 8
		grown, ok := arena_grow_slice(&doc.arena, ^Node, arr.items, arr.array_len, ncap)
		if !ok {
			return .Err_Alloc
		}
		arr.items = grown
	}
	arr.items[arr.array_len] = value
	arr.array_len += 1
	return .Ok
}

// document_destroy releases all arena memory allocated for doc.
document_destroy :: proc(doc: ^Document) {
	if doc == nil {
		return
	}
	arena_destroy(&doc.arena)
	doc^ = {}
}

// document_root returns the root table node when parsing succeeded, or nil.
@(require_results)
document_root :: proc(doc: ^Document) -> ^Node {
	if doc == nil || doc.err.status != .Ok {
		return nil
	}
	return doc.root
}

// document_error returns diagnostic details when parsing failed.
@(require_results)
document_error :: proc(doc: ^Document) -> Error {
	if doc == nil {
		return Error{status = .Err_Arg, message = "nil document"}
	}
	return doc.err
}

@(require_results)
as_string :: proc(node: ^Node) -> (string, bool) {
	if node == nil || node.kind != .String {
		return "", false
	}
	return node.str, true
}

@(require_results)
as_int :: proc(node: ^Node) -> (i64, bool) {
	if node == nil || node.kind != .Integer {
		return 0, false
	}
	return node.i, true
}

@(require_results)
as_float :: proc(node: ^Node) -> (f64, bool) {
	if node == nil || node.kind != .Float {
		return 0, false
	}
	return node.f, true
}

@(require_results)
as_bool :: proc(node: ^Node) -> (bool, bool) {
	if node == nil || node.kind != .Boolean {
		return false, false
	}
	return node.b, true
}

@(require_results)
as_datetime :: proc(node: ^Node) -> (Datetime, Kind, bool) {
	if node == nil {
		return {}, .String, false
	}
	#partial switch node.kind {
	case .Datetime_Offset, .Datetime_Local, .Date_Local, .Time_Local:
		return node.dt, node.kind, true
	}
	return {}, .String, false
}

@(require_results)
array_len :: proc(node: ^Node) -> int {
	return node.array_len if (node != nil && node.kind == .Array) else 0
}

@(require_results)
array_at :: proc(node: ^Node, index: int) -> ^Node {
	if node == nil || node.kind != .Array || index < 0 || index >= node.array_len {
		return nil
	}
	return node.items[index]
}

@(require_results)
table_len :: proc(node: ^Node) -> int {
	return node.table_len if (node != nil && node.kind == .Table) else 0
}

@(require_results)
table_at :: proc(node: ^Node, index: int) -> (key: string, val: ^Node, ok: bool) {
	if node == nil || node.kind != .Table || index < 0 || index >= node.table_len {
		return "", nil, false
	}
	e := node.entries[index]
	return e.key, e.value, true
}

@(require_results)
table_get :: proc(node: ^Node, key: string) -> ^Node {
	e := dom_table_find(node, key)
	return e.value if e != nil else nil
}

// seek walks a dot-separated key path (e.g. "server.tls.cert") inside table.
@(require_results)
seek :: proc(table: ^Node, dotted_path: string) -> ^Node {
	cur := table
	rest := dotted_path
	for len(rest) > 0 && cur != nil && cur.kind == .Table {
		dot := -1
		for i in 0 ..< len(rest) {
			if rest[i] == '.' {
				dot = i
				break
			}
		}
		seg := rest[:dot] if dot >= 0 else rest
		cur = table_get(cur, seg)
		if dot < 0 {
			break
		}
		rest = rest[dot + 1:]
	}
	return cur
}
