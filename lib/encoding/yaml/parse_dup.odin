// Duplicate mapping-key detection: linear comparisons for small maps (no
// hashing), open-addressed hashing beyond 16 entries, with YAML 1.2 Core
// Schema key equality (17 == 0x11, null == ~, quoted "1" != 1).
package yaml

import "base:runtime"
import "core:math"

KEY_STYLE_CONTAINER :: Scalar_Style(7)

@(private, require_results)
key_fields_kind :: proc(p: ^Parser, n: ^Node) -> Scalar_Kind {
	ct := resolve_tag_in(props_tags_slice(p), n.key_tag)
	switch ct {
	case .Str, .Non_Specific, .Other, .Map, .Seq:
		return .String
	case .Null:
		return .Null
	case .Bool:
		return .Bool
	case .Int:
		return .Int
	case .Float:
		return .Float
	case .None:
	}
	if node_key_is_null(n) {
		return .Null
	}
	if node_key_style(n) != .Plain {
		return .String
	}
	if len(n.key) == 0 {
		return .Null
	}
	return resolve_plain_scalar(n.key)
}

@(private, require_results)
key_hash_node :: proc(p: ^Parser, id: Node_Id) -> (h: u64, is_scalar: bool) {
	n := &p.tree.nodes[int(id)]
	if node_key_style(n) == KEY_STYLE_CONTAINER {
		return 0, false
	}
	if len(n.key_tag) == 0 && node_key_style(n) == .Plain {
		if node_key_is_null(n) {
			return fnv1a_bytes(0xcbf29ce484222325, []u8{u8(Scalar_Kind.Null)}), true
		}
		if len(n.key) > 0 && resolve_plain_scalar(n.key) == .String {
			base := fnv1a_bytes(0xcbf29ce484222325, []u8{u8(Scalar_Kind.String)})
			return fnv1a_str(base, n.key), true
		}
	}
	sk := key_fields_kind(p, n)
	base := fnv1a_bytes(0xcbf29ce484222325, []u8{u8(sk)})
	if sk == .Null {
		return base, true
	}
	return hash_scalar_value(base, sk, n.key), true
}

@(private, require_results)
plain_is_definitely_string :: #force_inline proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	c := s[0]
	if is_digit(c) || c == '.' || c == '+' || c == '-' || c == '~' {
		return false
	}
	if c == 'n' || c == 'N' {
		if len(s) == 4 && (s == "null" || s == "Null" || s == "NULL") {
			return false
		}
	} else if c == 't' || c == 'T' {
		if len(s) == 4 && (s == "true" || s == "True" || s == "TRUE") {
			return false
		}
	} else if c == 'f' || c == 'F' {
		if len(s) == 5 && (s == "false" || s == "False" || s == "FALSE") {
			return false
		}
	}
	return true
}

@(private, require_results)
key_nodes_equal :: proc(p: ^Parser, ia, ib: Node_Id) -> bool {
	na := &p.tree.nodes[int(ia)]
	nb := &p.tree.nodes[int(ib)]
	if node_key_style(na) == KEY_STYLE_CONTAINER || node_key_style(nb) == KEY_STYLE_CONTAINER {
		return false
	}
	// Fast path: identical untagged plain or quoted text is the same key unless
	// both resolve to a numeric/bool/null equivalence class with different
	// spellings (which requires text to differ anyway).
	if len(na.key_tag) == 0 && len(nb.key_tag) == 0 {
		if na.key == nb.key {
			ka := key_fields_kind(p, na)
			kb := key_fields_kind(p, nb)
			return ka == kb
		}
	}
	ska := key_fields_kind(p, na)
	skb := key_fields_kind(p, nb)
	if ska != skb {
		return false
	}
	if ska == .Null {
		return true
	}
	sa := na.key
	sb := nb.key
	switch ska {
	case .Null:
		return true
	case .Bool:
		ba, _ := parse_core_bool(sa)
		bb, _ := parse_core_bool(sb)
		return ba == bb
	case .Int:
		ia64, oia := parse_i64_str(sa)
		ib64, oib := parse_i64_str(sb)
		if oia && oib {
			return ia64 == ib64
		}
		if oia != oib {
			return false
		}
		ua, oua := parse_u64_str(sa)
		ub, oub := parse_u64_str(sb)
		if oua && oub {
			return ua == ub
		}
		if oua != oub {
			return false
		}
		na2, da := norm_decimal_digits(sa)
		nb2, db := norm_decimal_digits(sb)
		return na2 == nb2 && da == db
	case .Float:
		fa, _ := parse_float_value(sa)
		fb, _ := parse_float_value(sb)
		if math.is_nan(fa) && math.is_nan(fb) {
			return true
		}
		return fa == fb
	case .String:
		return sa == sb
	}
	return false
}

DUP_SMALL :: 16

@(private)
Dup_Set :: struct {
	small:       [DUP_SMALL]Node_Id,
	small_safe:  [DUP_SMALL]bool,
	n:           int,
	big_active:  bool,
	big_hashes:  [dynamic]u64,
	big_nodes:   [dynamic]Node_Id,
	big_slots:   [dynamic]i32,
	alloc:       runtime.Allocator,
}

@(private)
dup_set_destroy :: proc(ds: ^Dup_Set) {
	if ds.big_active {
		delete(ds.big_hashes)
		delete(ds.big_nodes)
		delete(ds.big_slots)
		ds.big_active = false
	}
}

@(private, require_results)
dup_big_insert_existing :: proc(p: ^Parser, ds: ^Dup_Set, h: u64, node: Node_Id) -> bool {
	mask := len(ds.big_slots) - 1
	slot := int(h) & mask
	for {
		if ds.big_slots[slot] < 0 {
			idx := len(ds.big_nodes)
			_, aerr := append(&ds.big_nodes, node)
			if aerr != nil {
				p_fail(p, .No_Mem, "Out of memory")
				return false
			}
			_, herr := append(&ds.big_hashes, h)
			if herr != nil {
				p_fail(p, .No_Mem, "Out of memory")
				return false
			}
			ds.big_slots[slot] = i32(idx)
			return true
		}
		slot = (slot + 1) & mask
	}
}

@(private, require_results)
dup_big_rehash :: proc(p: ^Parser, ds: ^Dup_Set) -> bool {
	if len(ds.big_slots) > max(int) / 2 {
		p_fail(p, .Limit, "Too many mapping keys")
		return false
	}
	new_cap := max(len(ds.big_slots) * 2, 64)
	slots, serr := make([dynamic]i32, new_cap, new_cap, ds.alloc)
	if serr != nil {
		p_fail(p, .No_Mem, "Out of memory")
		return false
	}
	for i in 0 ..< new_cap {
		slots[i] = -1
	}
	delete(ds.big_slots)
	ds.big_slots = slots
	mask := new_cap - 1
	for i in 0 ..< len(ds.big_nodes) {
		h := ds.big_hashes[i]
		slot := int(h) & mask
		for ds.big_slots[slot] >= 0 {
			slot = (slot + 1) & mask
		}
		ds.big_slots[slot] = i32(i)
	}
	return true
}

@(private, require_results)
dup_big_init :: proc(p: ^Parser, ds: ^Dup_Set) -> bool {
	alloc := p.tree.allocator
	ds.alloc = alloc
	nodes, nerr := make([dynamic]Node_Id, 0, 32, alloc)
	hashes, herr := make([dynamic]u64, 0, 32, alloc)
	slots, serr := make([dynamic]i32, 64, 64, alloc)
	if nerr != nil || herr != nil || serr != nil {
		if nerr == nil { delete(nodes) }
		if herr == nil { delete(hashes) }
		if serr == nil { delete(slots) }
		p_fail(p, .No_Mem, "Out of memory")
		return false
	}
	for i in 0 ..< 64 {
		slots[i] = -1
	}
	ds.big_nodes = nodes
	ds.big_hashes = hashes
	ds.big_slots = slots
	ds.big_active = true
	for i in 0 ..< ds.n {
		node := ds.small[i]
		h, _ := key_hash_node(p, node)
		if !dup_big_insert_existing(p, ds, h, node) {
			return false
		}
	}
	return true
}

@(private, require_results)
dup_big_check_add :: proc(p: ^Parser, ds: ^Dup_Set, node: Node_Id, h: u64, is_scalar: bool) -> bool {
	if !is_scalar {
		// Container keys never compare equal to each other; still record nothing.
		return true
	}
	if (len(ds.big_nodes) + 1) * 2 >= len(ds.big_slots) {
		if !dup_big_rehash(p, ds) {
			return false
		}
	}
	mask := len(ds.big_slots) - 1
	slot := int(h) & mask
	for {
		idx := ds.big_slots[slot]
		if idx < 0 {
			return dup_big_insert_existing(p, ds, h, node)
		}
		if ds.big_hashes[idx] == h && key_nodes_equal(p, ds.big_nodes[idx], node) {
			n := &p.tree.nodes[int(node)]
			p_set_error(p, .Dup_Key, n.line, n.col, 0, "Duplicate mapping key")
			return false
		}
		slot = (slot + 1) & mask
	}
}

@(private, require_results)
dup_check_add :: proc(p: ^Parser, ds: ^Dup_Set, node: Node_Id) -> bool {
	if p.opts.allow_dup_keys {
		return true
	}
	if !ds.big_active {
		bn := &p.tree.nodes[int(node)]
		b_plain := len(bn.key_tag) == 0 && node_key_style(bn) == .Plain && !node_key_is_null(bn)
		b_safe := b_plain && plain_is_definitely_string(bn.key)
		for i in 0 ..< ds.n {
			if b_safe && ds.small_safe[i] {
				an := &p.tree.nodes[int(ds.small[i])]
				if an.key == bn.key {
					p_set_error(p, .Dup_Key, bn.line, bn.col, 0, "Duplicate mapping key")
					return false
				}
				continue
			}
			if key_nodes_equal(p, ds.small[i], node) {
				p_set_error(p, .Dup_Key, bn.line, bn.col, 0, "Duplicate mapping key")
				return false
			}
		}
		if ds.n < DUP_SMALL {
			ds.small[ds.n] = node
			ds.small_safe[ds.n] = b_safe
			ds.n += 1
			return true
		}
		if !dup_big_init(p, ds) {
			return false
		}
	}
	h, is_scalar := key_hash_node(p, node)
	return dup_big_check_add(p, ds, node, h, is_scalar)
}
