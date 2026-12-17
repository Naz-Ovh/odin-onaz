// YAML 1.2 Core Schema scalar resolution, numbers, explicit core-tag
// validation, duplicate-key key hashing, and on-demand value accessors.
package yaml

import "core:math"
import "core:strconv"
import "core:strings"

@(private, rodata)
DIGIT_VAL := [256]u8{
	0 ..< 48   = 0xFF,
	48 ..= 57  = 0,
	58 ..< 65  = 0xFF,
	65 ..= 70  = 10,
	71 ..< 97  = 0xFF,
	97 ..= 102 = 10,
	103 ..= 255 = 0xFF,
}

@(private, require_results)
digit_lookup :: proc(c: u8) -> u8 {
	switch c {
	case '0' ..= '9':
		return c - '0'
	case 'A' ..= 'F':
		return c - 'A' + 10
	case 'a' ..= 'f':
		return c - 'a' + 10
	}
	return 0xFF
}

@(private, require_results)
parse_u64_dec :: proc(s: string) -> (val: u64, consumed: int, overflow: bool) {
	acc: u64
	i := 0
	for i < len(s) {
		d := digit_lookup(s[i])
		if d >= 10 {
			break
		}
		if acc > (max(u64) - u64(d)) / 10 {
			overflow = true
		} else {
			acc = acc * 10 + u64(d)
		}
		i += 1
	}
	if overflow {
		return max(u64), i, true
	}
	return acc, i, false
}

@(private, require_results)
parse_u64_hex :: proc(s: string) -> (val: u64, consumed: int, overflow: bool) {
	acc: u64
	i := 0
	for i < len(s) {
		d := digit_lookup(s[i])
		if d >= 16 {
			break
		}
		if (acc >> 60) != 0 {
			overflow = true
		} else {
			acc = (acc << 4) | u64(d)
		}
		i += 1
	}
	if overflow {
		return max(u64), i, true
	}
	return acc, i, false
}

@(private, require_results)
parse_u64_oct :: proc(s: string) -> (val: u64, consumed: int, overflow: bool) {
	acc: u64
	i := 0
	for i < len(s) {
		d := digit_lookup(s[i])
		if d >= 8 {
			break
		}
		if (acc >> 61) != 0 {
			overflow = true
		} else {
			acc = (acc << 3) | u64(d)
		}
		i += 1
	}
	if overflow {
		return max(u64), i, true
	}
	return acc, i, false
}

@(private, require_results)
parse_u64_str :: proc(s: string) -> (out: u64, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	val: u64
	consumed: int
	overflow: bool
	if len(s) >= 2 && s[0] == '0' && s[1] == 'x' {
		if len(s) < 3 || !is_hex(s[2]) {
			return 0, false
		}
		val, consumed, overflow = parse_u64_hex(s[2:])
		consumed += 2
	} else if len(s) >= 2 && s[0] == '0' && s[1] == 'o' {
		if len(s) < 3 || s[2] < '0' || s[2] > '7' {
			return 0, false
		}
		val, consumed, overflow = parse_u64_oct(s[2:])
		consumed += 2
	} else {
		if !is_digit(s[0]) {
			return 0, false
		}
		val, consumed, overflow = parse_u64_dec(s)
	}
	if overflow || consumed != len(s) {
		return 0, false
	}
	return val, true
}

@(private, require_results)
parse_i64_str :: proc(s: string) -> (out: i64, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	neg := false
	has_sign := false
	rest := s
	if rest[0] == '-' {
		neg = true
		has_sign = true
		rest = rest[1:]
	} else if rest[0] == '+' {
		has_sign = true
		rest = rest[1:]
	}
	if has_sign && len(rest) >= 2 && rest[0] == '0' && (rest[1] == 'x' || rest[1] == 'o') {
		return 0, false
	}
	uval, uok := parse_u64_str(rest)
	if !uok {
		return 0, false
	}
	if neg {
		limit := u64(max(i64)) + 1
		if uval > limit {
			return 0, false
		}
		if uval == limit {
			return min(i64), true
		}
		return -i64(uval), true
	}
	if uval > u64(max(i64)) {
		return 0, false
	}
	return i64(uval), true
}

@(private, require_results)
scan_int_decimal :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	i := 0
	if s[i] == '+' || s[i] == '-' {
		i += 1
		if i >= len(s) {
			return false
		}
	}
	if !is_digit(s[i]) {
		return false
	}
	for i < len(s) && is_digit(s[i]) {
		i += 1
	}
	return i == len(s)
}

@(private, require_results)
scan_int :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	i := 0
	if s[i] == '+' || s[i] == '-' {
		i += 1
		if i >= len(s) {
			return false
		}
	}
	if i == 0 && i + 1 < len(s) && s[i] == '0' {
		if s[i + 1] == 'x' {
			i += 2
			if i >= len(s) || !is_hex(s[i]) {
				return false
			}
			for i < len(s) && is_hex(s[i]) {
				i += 1
			}
			return i == len(s)
		}
		if s[i + 1] == 'o' {
			i += 2
			if i >= len(s) || s[i] < '0' || s[i] > '7' {
				return false
			}
			for i < len(s) && s[i] >= '0' && s[i] <= '7' {
				i += 1
			}
			return i == len(s)
		}
	}
	if !is_digit(s[i]) {
		return false
	}
	for i < len(s) && is_digit(s[i]) {
		i += 1
	}
	return i == len(s)
}

@(private, require_results)
scan_float :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	i := 0
	if s[i] == '+' || s[i] == '-' {
		i += 1
		if i >= len(s) {
			return false
		}
	}
	has_digits := false
	has_dot := false
	has_exp := false
	for i < len(s) && is_digit(s[i]) {
		has_digits = true
		i += 1
	}
	if i < len(s) && s[i] == '.' {
		has_dot = true
		i += 1
		for i < len(s) && is_digit(s[i]) {
			has_digits = true
			i += 1
		}
	}
	if !has_digits {
		return false
	}
	if i < len(s) && (s[i] == 'e' || s[i] == 'E') {
		has_exp = true
		i += 1
		if i < len(s) && (s[i] == '+' || s[i] == '-') {
			i += 1
		}
		if i >= len(s) || !is_digit(s[i]) {
			return false
		}
		for i < len(s) && is_digit(s[i]) {
			i += 1
		}
	}
	return i == len(s) && (has_dot || has_exp)
}

@(private, require_results)
parse_f64_str :: proc(s: string) -> (out: f64, ok: bool) {
	if !scan_float(s) && !scan_int_decimal(s) {
		return 0, false
	}
	v, pOk := strconv.parse_f64(s)
	return v, pOk
}

@(private)
Core_Tag :: enum u8 {
	None = 0,
	Non_Specific,
	Str,
	Null,
	Bool,
	Int,
	Float,
	Map,
	Seq,
	Other,
}

@(private, require_results)
match_yaml_core_suffix :: proc(suffix: string) -> Core_Tag {
	switch suffix {
	case "str":
		return .Str
	case "null":
		return .Null
	case "bool":
		return .Bool
	case "int":
		return .Int
	case "float":
		return .Float
	case "map":
		return .Map
	case "seq":
		return .Seq
	}
	return .Other
}

// resolve_tag_in resolves a raw YAML tag against the given %TAG directives.
@(private, require_results)
resolve_tag_in :: proc(tags: []Tag_Directive, tag: string) -> Core_Tag {
	if len(tag) == 0 {
		return .None
	}
	if tag == "!" {
		return .Non_Specific
	}
	YAML_NS :: "tag:yaml.org,2002:"
	if len(tag) >= 3 && tag[0] == '!' && tag[1] == '<' && tag[len(tag) - 1] == '>' {
		uri := tag[2 : len(tag) - 1]
		if strings.has_prefix(uri, YAML_NS) {
			return match_yaml_core_suffix(uri[len(YAML_NS):])
		}
		return .Other
	}
	if tag[0] != '!' {
		return .Other
	}
	handle_len := 1
	if len(tag) >= 2 && tag[1] == '!' {
		handle_len = 2
	} else {
		for i in 1 ..< len(tag) {
			if tag[i] == '!' {
				handle_len = i + 1
				break
			}
		}
	}
	handle := tag[:handle_len]
	suffix := tag[handle_len:]
	for td in tags {
		if td.handle == handle {
			if td.prefix == YAML_NS {
				return match_yaml_core_suffix(suffix)
			}
			return .Other
		}
	}
	if handle == "!!" {
		return match_yaml_core_suffix(suffix)
	}
	return .Other
}

@(private, require_results)
doc_tags_slice :: proc(t: ^Tree, doc_index: int) -> []Tag_Directive {
	if t == nil || doc_index < 0 || doc_index >= len(t.docs) {
		return nil
	}
	di := t.docs[doc_index]
	off := int(di.tags_off)
	cnt := int(di.tag_count)
	if off < 0 || cnt < 0 || off + cnt > len(t.tags) {
		return nil
	}
	return t.tags[off : off + cnt]
}

@(private, require_results)
resolve_node_tag :: proc(t: ^Tree, n: ^Node) -> Core_Tag {
	if n == nil || len(n.tag) == 0 {
		return .None
	}
	return resolve_tag_in(doc_tags_slice(t, int(n.doc_index)), n.tag)
}

@(private, require_results)
is_core_null :: proc(s: string) -> bool {
	return len(s) == 0 || s == "~" || s == "null" || s == "Null" || s == "NULL"
}

@(private, require_results)
parse_core_bool :: proc(s: string) -> (val: bool, ok: bool) {
	switch s {
	case "true", "True", "TRUE":
		return true, true
	case "false", "False", "FALSE":
		return false, true
	}
	return false, false
}

@(private, require_results)
parse_core_special_float :: proc(s: string) -> (val: f64, ok: bool) {
	switch s {
	case ".nan", ".NaN", ".NAN":
		return math.nan_f64(), true
	case ".inf", ".Inf", ".INF", "+.inf", "+.Inf", "+.INF":
		return math.inf_f64(1), true
	case "-.inf", "-.Inf", "-.INF":
		return math.inf_f64(-1), true
	}
	return 0, false
}

@(private, require_results)
resolve_plain_scalar :: proc(s: string) -> Scalar_Kind {
	n := len(s)
	if n == 0 {
		return .Null
	}
	c := s[0]
	switch c {
	case '~':
		return .Null if n == 1 else .String
	case 'n', 'N':
		if n == 4 && (s == "null" || s == "Null" || s == "NULL") {
			return .Null
		}
		return .String
	case 't', 'T':
		if n == 4 && (s == "true" || s == "True" || s == "TRUE") {
			return .Bool
		}
		return .String
	case 'f', 'F':
		if n == 5 && (s == "false" || s == "False" || s == "FALSE") {
			return .Bool
		}
		return .String
	case '.':
		if n == 4 && (s == ".nan" || s == ".NaN" || s == ".NAN" || s == ".inf" || s == ".Inf" || s == ".INF") {
			return .Float
		}
		if scan_float(s) {
			return .Float
		}
		return .String
	case '+', '-':
		if n == 5 && (s == "+.inf" || s == "+.Inf" || s == "+.INF" || s == "-.inf" || s == "-.Inf" || s == "-.INF") {
			return .Float
		}
		if scan_int(s) {
			return .Int
		}
		if scan_float(s) {
			return .Float
		}
		return .String
	case '0' ..= '9':
		if scan_int(s) {
			return .Int
		}
		if scan_float(s) {
			return .Float
		}
		return .String
	}
	return .String
}

// validate_core_tagged_scalar checks whether a scalar matches an explicit Core Schema tag.
@(private, require_results)
validate_core_tagged_scalar :: proc(s: string, ct: Core_Tag) -> bool {
	switch ct {
	case .Null:
		return is_core_null(s)
	case .Bool:
		_, ok := parse_core_bool(s)
		return ok
	case .Int:
		return scan_int(s)
	case .Float:
		_, sok := parse_core_special_float(s)
		return sok || scan_float(s) || scan_int_decimal(s)
	case .None, .Non_Specific, .Str, .Map, .Seq, .Other:
		return true
	}
	return true
}

@(private, require_results)
deref_alias :: proc(t: ^Tree, id: Node_Id) -> Node_Id {
	cur := id
	for _ in 0 ..< 64 {
		if !node_ok(t, cur) {
			return NO_NODE
		}
		n := &t.nodes[int(cur)]
		if n.kind != .Alias || n.alias_target == NO_NODE {
			return cur
		}
		cur = n.alias_target
	}
	return cur
}

@(private, require_results)
scalar_kind_node :: proc(t: ^Tree, n: ^Node) -> Scalar_Kind {
	ct := resolve_node_tag(t, n)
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
	if n.kind == .Null {
		return .Null
	}
	if n.kind != .Scalar || node_val_style(n) != .Plain {
		return .String
	}
	if len(n.val) == 0 {
		return .Null
	}
	return resolve_plain_scalar(n.val)
}

@(require_results)
scalar_kind :: proc(t: ^Tree, id: Node_Id) -> Scalar_Kind {
	d := deref_alias(t, id)
	if d == NO_NODE {
		return .Null
	}
	return scalar_kind_node(t, &t.nodes[int(d)])
}

@(require_results)
parse_float_value :: proc(s: string) -> (f64, bool) {
	if sv, sok := parse_core_special_float(s); sok {
		return sv, true
	}
	return parse_f64_str(s)
}

@(require_results)
as_bool :: proc(t: ^Tree, id: Node_Id) -> (val: bool, ok: bool) {
	if scalar_kind(t, id) != .Bool {
		return false, false
	}
	d := deref_alias(t, id)
	if d == NO_NODE {
		return false, false
	}
	return parse_core_bool(t.nodes[int(d)].val)
}

@(require_results)
as_int :: proc(t: ^Tree, id: Node_Id) -> (val: i64, ok: bool) {
	if scalar_kind(t, id) != .Int {
		return 0, false
	}
	d := deref_alias(t, id)
	if d == NO_NODE {
		return 0, false
	}
	return parse_i64_str(t.nodes[int(d)].val)
}

@(require_results)
as_uint :: proc(t: ^Tree, id: Node_Id) -> (val: u64, ok: bool) {
	if scalar_kind(t, id) != .Int {
		return 0, false
	}
	d := deref_alias(t, id)
	if d == NO_NODE {
		return 0, false
	}
	return parse_u64_str(t.nodes[int(d)].val)
}

@(require_results)
as_float :: proc(t: ^Tree, id: Node_Id) -> (val: f64, ok: bool) {
	sk := scalar_kind(t, id)
	if sk != .Float && sk != .Int {
		return 0, false
	}
	d := deref_alias(t, id)
	if d == NO_NODE {
		return 0, false
	}
	return parse_float_value(t.nodes[int(d)].val)
}

@(require_results)
is_null :: proc(t: ^Tree, id: Node_Id) -> bool {
	if id == NO_NODE {
		return true
	}
	return scalar_kind(t, id) == .Null
}

@(private, require_results)
fnv1a_bytes :: proc(h: u64, data: []u8) -> u64 {
	res := h
	for b in data {
		res = (res ~ u64(b)) * 0x100000001b3
	}
	return res
}

@(private, require_results)
fnv1a_str :: proc(h: u64, s: string) -> u64 {
	res := h
	// Safe: read-only byte view aliases the string storage for this loop only.
	bs := transmute([]u8)s
	for b in bs {
		res = (res ~ u64(b)) * 0x100000001b3
	}
	return res
}

@(private, require_results)
norm_decimal_digits :: proc(s: string) -> (neg: bool, digits: string) {
	i := 0
	if i < len(s) && (s[i] == '+' || s[i] == '-') {
		neg = s[i] == '-'
		i += 1
	}
	for i + 1 < len(s) && s[i] == '0' {
		i += 1
	}
	digits = s[i:]
	if digits == "0" {
		neg = false
	}
	return neg, digits
}

// hash_scalar_value hashes a resolved scalar value after the kind-tagged seed.
@(private, require_results)
hash_scalar_value :: proc(base: u64, sk: Scalar_Kind, s: string) -> u64 {
	switch sk {
	case .Null:
		return base
	case .Bool:
		b, _ := parse_core_bool(s)
		return fnv1a_bytes(base, []u8{1 if b else 0})
	case .Int:
		if iv, ok := parse_i64_str(s); ok {
			// Safe: hash the 8-byte integer representation; value bits only.
			buf := transmute([8]u8)iv
			return fnv1a_bytes(base, buf[:])
		}
		neg, digs := norm_decimal_digits(s)
		h1 := fnv1a_bytes(base, []u8{1 if neg else 0})
		return fnv1a_str(h1, digs)
	case .Float:
		fv, _ := parse_float_value(s)
		if math.is_nan(fv) {
			return fnv1a_bytes(base, []u8{0xFA, 0xCE})
		}
		if fv == 0 {
			fv = 0
		}
		// Safe: hash the 8-byte float representation; value bits only.
		buf := transmute([8]u8)fv
		return fnv1a_bytes(base, buf[:])
	case .String:
		return fnv1a_str(base, s)
	}
	return base
}

// hash_key hashes a mapping key by resolved Core Schema value for duplicate detection.
@(private, require_results)
hash_key :: proc(t: ^Tree, id: Node_Id) -> (h: u64, is_scalar: bool) {
	nid := deref_alias(t, id)
	if nid == NO_NODE {
		return fnv1a_bytes(0xcbf29ce484222325, []u8{u8(Scalar_Kind.Null)}), true
	}
	n := &t.nodes[int(nid)]
	if n.kind == .Null {
		return fnv1a_bytes(0xcbf29ce484222325, []u8{u8(Scalar_Kind.Null)}), true
	}
	if n.kind != .Scalar {
		return 0, false
	}
	// Fast path for untagged single-line plain string keys (the common case).
	if len(n.tag) == 0 && node_val_style(n) == .Plain {
		val := n.val
		if len(val) > 0 && resolve_plain_scalar(val) == .String {
			base := fnv1a_bytes(0xcbf29ce484222325, []u8{u8(Scalar_Kind.String)})
			return fnv1a_str(base, val), true
		}
	}
	sk := scalar_kind_node(t, n)
	base := fnv1a_bytes(0xcbf29ce484222325, []u8{u8(sk)})
	if sk == .Null {
		return base, true
	}
	return hash_scalar_value(base, sk, n.val), true
}

// keys_equal compares two mapping keys by resolved Core Schema value.
@(private, require_results)
keys_equal :: proc(t: ^Tree, ka, kb: Node_Id) -> bool {
	a := deref_alias(t, ka)
	b := deref_alias(t, kb)
	if a == NO_NODE || b == NO_NODE {
		return a == b
	}
	na := &t.nodes[int(a)]
	nb := &t.nodes[int(b)]
	if na.kind == .Seq || na.kind == .Map || na.kind == .Alias {
		return false
	}
	if nb.kind == .Seq || nb.kind == .Map || nb.kind == .Alias {
		return false
	}
	ska := scalar_kind_node(t, na)
	skb := scalar_kind_node(t, nb)
	if ska != skb {
		return false
	}
	if ska == .Null {
		return true
	}
	sa := na.val
	sb := nb.val
	switch ska {
	case .Null:
		return true
	case .Bool:
		ba, _ := parse_core_bool(sa)
		bb, _ := parse_core_bool(sb)
		return ba == bb
	case .Int:
		ia, oia := parse_i64_str(sa)
		ib, oib := parse_i64_str(sb)
		if oia && oib {
			return ia == ib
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
