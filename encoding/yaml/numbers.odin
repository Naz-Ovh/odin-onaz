// Locale-independent YAML 1.2 number scanners, checked parsers, and the single
// Core Schema + tag scalar resolver for onaz:encoding/yaml.
package yaml

import "base:runtime"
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
	base := DIGIT_VAL[c]
	if base == 0xFF {
		return 0xFF
	}
	if c >= '0' && c <= '9' {
		return c - '0'
	}
	if c >= 'A' && c <= 'F' {
		return c - 'A' + 10
	}
	if c >= 'a' && c <= 'f' {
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

// parse_u64_str parses an unsigned YAML 1.2 integer (decimal, 0x hex, 0o octal).
@(require_results)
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

// parse_i64_str parses a signed YAML 1.2 integer (optional +/- dec, or unsigned 0x/0o).
@(require_results)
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

// parse_f64_str parses a finite decimal/scientific float in C locale (always '.').
@(require_results)
parse_f64_str :: proc(s: string) -> (out: f64, ok: bool) {
	if !scan_float(s) && !scan_int_decimal(s) {
		return 0, false
	}
	return strconv.parse_f64(s)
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

// scan_int checks whether s matches YAML 1.2 Core Schema integer syntax.
@(require_results)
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

// scan_float checks whether s matches YAML 1.2 Core Schema finite float syntax.
@(require_results)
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

// resolve_tag resolves a YAML 1.2 tag span (accounting for %TAG directives on doc).
@(private, require_results)
resolve_tag :: proc(doc: ^Document, tag_span: Span) -> Core_Tag {
	if doc == nil || tag_span.len == 0 {
		return .None
	}
	t := span_slice(doc, tag_span)
	if len(t) == 0 {
		return .None
	}
	if t == "!" {
		return .Non_Specific
	}
	YAML_NS :: "tag:yaml.org,2002:"
	if len(t) >= 3 && t[0] == '!' && t[1] == '<' && t[len(t) - 1] == '>' {
		uri := t[2 : len(t) - 1]
		if strings.has_prefix(uri, YAML_NS) {
			return match_yaml_core_suffix(uri[len(YAML_NS):])
		}
		return .Other
	}
	if t[0] != '!' {
		return .Other
	}
	handle_len := 1
	if len(t) >= 2 && t[1] == '!' {
		handle_len = 2
	} else {
		for i in 1 ..< len(t) {
			if t[i] == '!' {
				handle_len = i + 1
				break
			}
		}
	}
	handle := t[:handle_len]
	suffix := t[handle_len:]
	for i in 0 ..< int(doc.tag_count) {
		td := doc.tags[i]
		if span_slice(doc, td.handle) == handle {
			if span_slice(doc, td.prefix) == YAML_NS {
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

// is_core_null reports whether s matches YAML 1.2 Core Schema null (~|null|Null|NULL|empty).
@(private, require_results)
is_core_null :: proc(s: string) -> bool {
	return len(s) == 0 || s == "~" || s == "null" || s == "Null" || s == "NULL"
}

// parse_core_bool parses strictly YAML 1.2 Core Schema bools (true|True|TRUE|false|False|FALSE).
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

// parse_core_special_float parses strictly YAML 1.2 Core Schema .inf/.nan case variants.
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

// resolve_plain_scalar classifies a plain scalar string using YAML 1.2 Core Schema rules.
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

@(private, require_results)
has_ascii_break :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] == '\n' || s[i] == '\r' {
			return true
		}
	}
	return false
}

// decode_scalar_view returns decoded scalar text without allocating for single-line plain scalars.
@(private, require_results)
decode_scalar_view :: proc(doc: ^Document, n: ^Node, alloc: runtime.Allocator) -> (s: string, allocated, ok: bool) {
	if doc == nil || n == nil || n.kind == .Null || n.kind == .None {
		return "", false, n != nil && (n.kind == .Null || n.kind == .None)
	}
	if n.kind != .Scalar {
		return "", false, false
	}
	raw := span_slice(doc, n.span)
	if n.style == .Plain && !has_ascii_break(raw) {
		return raw, false, true
	}
	dec, dok := scalar_string(doc, n, alloc)
	if !dok {
		return "", false, false
	}
	return dec, true, true
}

// resolve_scalar_kind is the single YAML 1.2 Core Schema + tag resolver used everywhere.
@(private, require_results)
resolve_scalar_kind :: proc(doc: ^Document, n: ^Node) -> Scalar_Kind {
	if n == nil || n.kind == .None {
		return .Null
	}
	ct := resolve_tag(doc, n.tag)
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
	if n.kind != .Scalar || n.style != .Plain {
		return .String
	}
	if n.span.len == 0 {
		return .String if .Explicit_Empty in n.scalar_flags else .Null
	}
	return resolve_plain_scalar(span_slice(doc, n.span))
}

// validate_core_tagged_scalar checks whether a scalar node matches an explicit Core Schema tag.
@(private, require_results)
validate_core_tagged_scalar :: proc(doc: ^Document, n: ^Node, ct: Core_Tag, alloc: runtime.Allocator) -> bool {
	s, salloc, sok := decode_scalar_view(doc, n, alloc)
	defer if salloc {
		delete(s, alloc)
	}
	if !sok {
		return false
	}
	#partial switch ct {
	case .Null:
		return is_core_null(s)
	case .Bool:
		_, ok := parse_core_bool(s)
		return ok
	case .Int:
		return scan_int(s)
	case .Float:
		_, sok_f := parse_core_special_float(s)
		return sok_f || scan_float(s) || scan_int_decimal(s)
	}
	return true
}

@(private, require_results)
deref_key_alias :: proc(n: ^Node) -> ^Node {
	cur := n
	for steps := 0; cur != nil && cur.kind == .Alias && cur.alias_target != nil && steps < 64; steps += 1 {
		cur = cur.alias_target
	}
	return cur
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

@(private, require_results)
fnv1a_bytes :: proc(h: u64, data: []u8) -> u64 {
	res := h
	for b in data {
		res = (res ~ u64(b)) * 0x100000001b3
	}
	return res
}

// hash_scalar_key hashes a resolved scalar key for duplicate-key detection.
@(private, require_results)
hash_scalar_key :: proc(doc: ^Document, node: ^Node, alloc: runtime.Allocator) -> (h: u64, is_scalar: bool) {
	n := node
	if n != nil && n.kind == .Alias {
		n = deref_key_alias(n)
	}
	if n == nil || n.kind == .None || n.kind == .Null {
		return fnv1a_bytes(0xcbf29ce484222325, []u8{u8(Scalar_Kind.Null)}), true
	}
	if n.kind != .Scalar {
		return 0, false
	}
	// Fast path for untagged single-line plain scalars (the common mapping key case).
	if n.tag.len == 0 && n.style == .Plain {
		raw := span_slice(doc, n.span)
		if resolve_plain_scalar(raw) == .String {
			res := u64(0xcbf29ce484222325) ~ u64(Scalar_Kind.String)
			res *= 0x100000001b3
			saw_break := false
			for i in 0 ..< len(raw) {
				b := raw[i]
				if b == '\n' || b == '\r' {
					saw_break = true
					break
				}
				res = (res ~ u64(b)) * 0x100000001b3
			}
			if !saw_break {
				return res, true
			}
		}
	}
	sk := resolve_scalar_kind(doc, n)
	base := fnv1a_bytes(0xcbf29ce484222325, []u8{u8(sk)})
	if sk == .Null {
		return base, true
	}
	s, salloc, sok := decode_scalar_view(doc, n, alloc)
	defer if salloc {
		delete(s, alloc)
	}
	if !sok {
		return base, true
	}
	switch sk {
	case .Null:
		return base, true
	case .Bool:
		b, _ := parse_core_bool(s)
		return fnv1a_bytes(base, []u8{1 if b else 0}), true
	case .Int:
		if iv, ok := parse_i64_str(s); ok {
			buf := transmute([8]u8)iv
			return fnv1a_bytes(base, buf[:]), true
		}
		neg, digs := norm_decimal_digits(s)
		h1 := fnv1a_bytes(base, []u8{1 if neg else 0})
		return fnv1a_bytes(h1, transmute([]u8)digs), true
	case .Float:
		fv: f64
		if sv, sok_f := parse_core_special_float(s); sok_f {
			fv = sv
		} else {
			fv, _ = parse_f64_str(s)
		}
		if math.is_nan(fv) {
			return fnv1a_bytes(base, []u8{0xFA, 0xCE}), true
		}
		if fv == 0 {
			fv = 0
		}
		buf := transmute([8]u8)fv
		return fnv1a_bytes(base, buf[:]), true
	case .String:
		return fnv1a_bytes(base, transmute([]u8)s), true
	}
	return base, true
}

// scalar_keys_equal compares two mapping keys by resolved YAML 1.2 Core Schema value.
@(private, require_results)
scalar_keys_equal :: proc(doc: ^Document, ka, kb: ^Node, alloc: runtime.Allocator) -> bool {
	a := deref_key_alias(ka)
	b := deref_key_alias(kb)
	if a != nil && (a.kind == .Seq || a.kind == .Map || a.kind == .Alias) {
		return false
	}
	if b != nil && (b.kind == .Seq || b.kind == .Map || b.kind == .Alias) {
		return false
	}
	ska := resolve_scalar_kind(doc, a)
	skb := resolve_scalar_kind(doc, b)
	if ska != skb {
		return false
	}
	if ska == .Null {
		return true
	}
	sa, aa, oka := decode_scalar_view(doc, a, alloc)
	defer if aa {
		delete(sa, alloc)
	}
	sb, ab, okb := decode_scalar_view(doc, b, alloc)
	defer if ab {
		delete(sb, alloc)
	}
	if !oka || !okb {
		return false
	}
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
		na, da := norm_decimal_digits(sa)
		nb, db := norm_decimal_digits(sb)
		return na == nb && da == db
	case .Float:
		fa, fb: f64
		if sva, soka := parse_core_special_float(sa); soka {
			fa = sva
		} else {
			fa, _ = parse_f64_str(sa)
		}
		if svb, sokb := parse_core_special_float(sb); sokb {
			fb = svb
		} else {
			fb, _ = parse_f64_str(sb)
		}
		if math.is_nan(fa) && math.is_nan(fb) {
			return true
		}
		return fa == fb
	case .String:
		return sa == sb
	}
	return false
}
