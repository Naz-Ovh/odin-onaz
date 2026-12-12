package bencode

// Strict BEP 3 bencode: ints (no leading zeros, no -0), byte strings,
// lists and dictionaries. Decoded bytes and keys are owned copies; list
// and dict values keep a borrowed raw span (the exact encoded bytes) so
// callers can hash a dictionary, e.g. a torrent info dict, without
// re-encoding. Dict input order is preserved (real torrents are not
// always sorted); encoding writes keys sorted. Duplicate dict keys are
// rejected. Nesting is limited to MAX_DEPTH.

import "core:mem"
import "core:slice"

MAX_DEPTH :: 64

// Error_Kind is what was wrong with the input. None means success.
Error_Kind :: enum {
	None,
	Unexpected_End,
	Invalid_Byte,
	Bad_Integer,
	Integer_Overflow,
	Leading_Zero,
	Negative_Zero,
	Length_Overflow,
	Too_Deep,
	Trailing_Data,
	Duplicate_Key,
	Non_String_Key,
	Out_Of_Memory,
}

// Error carries the kind and the byte offset where it was found (for
// Duplicate_Key, the offset of the dictionary start).
Error :: struct {
	kind:   Error_Kind,
	offset: int,
}

make_error :: proc "contextless" (kind: Error_Kind, offset: int) -> Error {
	return Error{kind = kind, offset = offset}
}

// Dict_Entry is one key/value pair of a Dict.
Dict_Entry :: struct {
	key:   []u8,
	value: Value,
}

// List is a decoded list; raw is the borrowed encoded span, l through e.
List :: struct {
	items: []Value,
	raw:   []u8,
}

// Dict is a decoded dictionary; raw is the borrowed encoded span, d
// through e. Entries keep input order.
Dict :: struct {
	entries: []Dict_Entry,
	raw:     []u8,
}

// Value is one decoded bencode value: i64 for integers, []u8 for byte
// strings (owned copies), List and Dict for containers.
Value :: union {
	i64,
	[]u8,
	List,
	Dict,
}

// value_destroy frees everything decode allocated for v. The raw spans
// are borrowed from the decode input and are not freed.
value_destroy :: proc(v: Value, allocator := context.allocator) {
	switch val in v {
	case i64:
	case []u8:
		if len(val) > 0 {
			delete(val, allocator)
		}
	case List:
		for item in val.items {
			value_destroy(item, allocator)
		}
		if len(val.items) > 0 {
			delete(val.items, allocator)
		}
	case Dict:
		for entry in val.entries {
			if len(entry.key) > 0 {
				delete(entry.key, allocator)
			}
			value_destroy(entry.value, allocator)
		}
		if len(val.entries) > 0 {
			delete(val.entries, allocator)
		}
	}
}

// dict_get returns the value for key, or nil when absent.
dict_get :: proc(d: ^Dict, key: string) -> ^Value {
	if d == nil {
		return nil
	}
	kb := transmute([]u8)key
	for i in 0 ..< len(d.entries) {
		if slice.equal(d.entries[i].key, kb) {
			return &d.entries[i].value
		}
	}
	return nil
}

// dict_get_int returns the integer for key.
dict_get_int :: proc(d: ^Dict, key: string) -> (i64, bool) {
	v := dict_get(d, key)
	if v == nil {
		return 0, false
	}
	return value_as_int(v^)
}

// dict_get_bytes returns the byte string for key.
dict_get_bytes :: proc(d: ^Dict, key: string) -> ([]u8, bool) {
	v := dict_get(d, key)
	if v == nil {
		return nil, false
	}
	return value_as_bytes(v^)
}

// dict_get_list returns the list for key (a borrowed copy of the list
// header; its items stay owned by the parent value).
dict_get_list :: proc(d: ^Dict, key: string) -> (List, bool) {
	v := dict_get(d, key)
	if v == nil {
		return List{}, false
	}
	return value_as_list(v^)
}

// dict_get_dict returns the dict for key (a borrowed copy of the dict
// header; its entries stay owned by the parent value).
dict_get_dict :: proc(d: ^Dict, key: string) -> (Dict, bool) {
	v := dict_get(d, key)
	if v == nil {
		return Dict{}, false
	}
	return value_as_dict(v^)
}

// value_as_int unwraps an integer value.
value_as_int :: proc(v: Value) -> (i64, bool) {
	if i, ok := v.(i64); ok {
		return i, true
	}
	return 0, false
}

// value_as_bytes unwraps a byte-string value.
value_as_bytes :: proc(v: Value) -> ([]u8, bool) {
	if b, ok := v.([]u8); ok {
		return b, true
	}
	return nil, false
}

// value_as_list unwraps a list value.
value_as_list :: proc(v: Value) -> (List, bool) {
	if l, ok := v.(List); ok {
		return l, true
	}
	return List{}, false
}

// value_as_dict unwraps a dict value.
value_as_dict :: proc(v: Value) -> (Dict, bool) {
	if d, ok := v.(Dict); ok {
		return d, true
	}
	return Dict{}, false
}

bytes_less :: proc (a, b: []u8) -> bool {
	n := len(a)
	if len(b) < n {
		n = len(b)
	}
	for i in 0 ..< n {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return len(a) < len(b)
}

dict_entry_less :: proc (a, b: Dict_Entry) -> bool {
	return bytes_less(a.key, b.key)
}

// ---- decoder ----

Parser :: struct {
	data:      []u8,
	pos:       int,
	allocator: mem.Allocator,
}

peek_byte :: proc(p: ^Parser) -> (u8, bool) {
	if p.pos >= len(p.data) {
		return 0, false
	}
	return p.data[p.pos], true
}

// decode parses one value that must span the whole input.
decode :: proc(data: []u8, allocator := context.allocator) -> (Value, Error) {
	v, used, err := decode_prefix(data, allocator)
	if err.kind != .None {
		return nil, err
	}
	if used != len(data) {
		value_destroy(v, allocator)
		return nil, make_error(.Trailing_Data, used)
	}
	return v, Error{}
}

// decode_prefix parses one value at the start and reports bytes used.
decode_prefix :: proc(data: []u8, allocator := context.allocator) -> (Value, int, Error) {
	p := Parser{data = data, pos = 0, allocator = allocator}
	v, err := parse_value(&p, 0)
	if err.kind != .None {
		return nil, 0, err
	}
	return v, p.pos, Error{}
}

parse_value :: proc(p: ^Parser, depth: int) -> (Value, Error) {
	c, ok := peek_byte(p)
	if !ok {
		return nil, make_error(.Unexpected_End, p.pos)
	}
	switch c {
	case 'i':
		return parse_int(p)
	case 'l':
		return parse_list(p, depth)
	case 'd':
		return parse_dict(p, depth)
	case '0'..='9':
		bs, err := parse_bytes(p)
		if err.kind != .None {
			return nil, err
		}
		return bs, Error{}
	}
	return nil, make_error(.Invalid_Byte, p.pos)
}

parse_int :: proc(p: ^Parser) -> (Value, Error) {
	p.pos += 1
	negative := false
	if p.pos < len(p.data) && p.data[p.pos] == '-' {
		negative = true
		p.pos += 1
	}
	digits_at := p.pos
	acc: i128 = 0
	for {
		if p.pos >= len(p.data) {
			return nil, make_error(.Unexpected_End, p.pos)
		}
		c := p.data[p.pos]
		if c == 'e' {
			break
		}
		if c < '0' || c > '9' {
			return nil, make_error(.Bad_Integer, p.pos)
		}
		acc = acc * 10 + i128(c - '0')
		if acc > i128(max(i64)) + 1 {
			return nil, make_error(.Integer_Overflow, digits_at)
		}
		p.pos += 1
	}
	ndigits := p.pos - digits_at
	if ndigits == 0 {
		return nil, make_error(.Bad_Integer, p.pos)
	}
	if negative && acc == 0 && ndigits == 1 {
		return nil, make_error(.Negative_Zero, digits_at - 1)
	}
	if ndigits > 1 && p.data[digits_at] == '0' {
		return nil, make_error(.Leading_Zero, digits_at)
	}
	if !negative && acc == i128(max(i64)) + 1 {
		return nil, make_error(.Integer_Overflow, digits_at)
	}
	p.pos += 1
	signed: i128 = acc
	if negative {
		signed = -acc
	}
	return i64(signed), Error{}
}

// parse_bytes reads a byte string and returns an owned copy.
parse_bytes :: proc(p: ^Parser) -> ([]u8, Error) {
	start := p.pos
	length64: u64 = 0
	for {
		if p.pos >= len(p.data) {
			return nil, make_error(.Unexpected_End, p.pos)
		}
		c := p.data[p.pos]
		if c == ':' {
			break
		}
		if c < '0' || c > '9' {
			return nil, make_error(.Invalid_Byte, p.pos)
		}
		digit := u64(c - '0')
		if length64 > (max(u64) - digit) / 10 {
			return nil, make_error(.Length_Overflow, start)
		}
		length64 = length64 * 10 + digit
		p.pos += 1
	}
	if p.pos - start > 1 && p.data[start] == '0' {
		return nil, make_error(.Leading_Zero, start)
	}
	p.pos += 1
	if length64 > u64(len(p.data) - p.pos) {
		return nil, make_error(.Unexpected_End, len(p.data))
	}
	length := int(length64)
	out := make([]u8, length, p.allocator)
	if length > 0 {
		copy(out, p.data[p.pos:p.pos + length])
	}
	p.pos += length
	return out, Error{}
}

enter_depth :: proc(depth: int, pos: int) -> (int, Error) {
	nd := depth + 1
	if nd > MAX_DEPTH {
		return 0, make_error(.Too_Deep, pos)
	}
	return nd, Error{}
}

parse_list :: proc(p: ^Parser, depth: int) -> (Value, Error) {
	nd, derr := enter_depth(depth, p.pos)
	if derr.kind != .None {
		return nil, derr
	}
	start := p.pos
	p.pos += 1
	items := make([dynamic]Value, p.allocator)
	for {
		c, ok := peek_byte(p)
		if !ok {
			destroy_dyn_values(items, p.allocator)
			return nil, make_error(.Unexpected_End, p.pos)
		}
		if c == 'e' {
			break
		}
		item, err := parse_value(p, nd)
		if err.kind != .None {
			destroy_dyn_values(items, p.allocator)
			return nil, err
		}
		_, aerr := append(&items, item)
		if aerr != nil {
			value_destroy(item, p.allocator)
			destroy_dyn_values(items, p.allocator)
			return nil, make_error(.Out_Of_Memory, p.pos)
		}
	}
	p.pos += 1
	return List{items = items[:], raw = p.data[start:p.pos]}, Error{}
}

destroy_dyn_values :: proc(items: [dynamic]Value, allocator: mem.Allocator) {
	for item in items {
		value_destroy(item, allocator)
	}
	delete(items)
}

parse_dict :: proc(p: ^Parser, depth: int) -> (Value, Error) {
	nd, derr := enter_depth(depth, p.pos)
	if derr.kind != .None {
		return nil, derr
	}
	start := p.pos
	p.pos += 1
	entries := make([dynamic]Dict_Entry, p.allocator)
	for {
		c, ok := peek_byte(p)
		if !ok {
			destroy_dyn_entries(entries, p.allocator)
			return nil, make_error(.Unexpected_End, p.pos)
		}
		if c == 'e' {
			break
		}
		if c < '0' || c > '9' {
			destroy_dyn_entries(entries, p.allocator)
			return nil, make_error(.Non_String_Key, p.pos)
		}
		key, kerr := parse_bytes(p)
		if kerr.kind != .None {
			destroy_dyn_entries(entries, p.allocator)
			return nil, kerr
		}
		val, verr := parse_value(p, nd)
		if verr.kind != .None {
			if len(key) > 0 {
				delete(key, p.allocator)
			}
			destroy_dyn_entries(entries, p.allocator)
			return nil, verr
		}
		_, aerr := append(&entries, Dict_Entry{key = key, value = val})
		if aerr != nil {
			if len(key) > 0 {
				delete(key, p.allocator)
			}
			value_destroy(val, p.allocator)
			destroy_dyn_entries(entries, p.allocator)
			return nil, make_error(.Out_Of_Memory, p.pos)
		}
	}
	p.pos += 1
	dup, dup_ok := has_duplicate_keys(entries[:], p.allocator)
	if !dup_ok {
		destroy_dyn_entries(entries, p.allocator)
		return nil, make_error(.Out_Of_Memory, start)
	}
	if dup {
		destroy_dyn_entries(entries, p.allocator)
		return nil, make_error(.Duplicate_Key, start)
	}
	return Dict{entries = entries[:], raw = p.data[start:p.pos]}, Error{}
}

destroy_dyn_entries :: proc(entries: [dynamic]Dict_Entry, allocator: mem.Allocator) {
	for entry in entries {
		if len(entry.key) > 0 {
			delete(entry.key, allocator)
		}
		value_destroy(entry.value, allocator)
	}
	delete(entries)
}

// has_duplicate_keys: sorted input is checked in one pass; otherwise a
// sorted copy of the key slices is compared.
has_duplicate_keys :: proc(entries: []Dict_Entry, allocator: mem.Allocator) -> (bool, bool) {
	sorted := true
	for i in 1 ..< len(entries) {
		if !bytes_less(entries[i - 1].key, entries[i].key) {
			sorted = false
			break
		}
	}
	if sorted {
		return false, true
	}
	if len(entries) == 0 {
		return false, true
	}
	keys := make([][]u8, len(entries), allocator)
	for i in 0 ..< len(entries) {
		keys[i] = entries[i].key
	}
	slice.sort_by(keys, bytes_less)
	dup := false
	for i in 1 ..< len(keys) {
		if slice.equal(keys[i - 1], keys[i]) {
			dup = true
			break
		}
	}
	delete(keys, allocator)
	return dup, true
}

// ---- encoder ----

// encode writes v in canonical form (dict keys sorted) to a new slice.
encode :: proc(v: Value, allocator := context.allocator) -> ([]u8, Error) {
	buf := make([dynamic]u8, allocator)
	err := encode_into(&buf, v, allocator)
	if err.kind != .None {
		delete(buf)
		return nil, err
	}
	out := buf[:]
	// Detach the slice from the dynamic array: the backing now belongs
	// to the returned slice and must be freed with delete(out).
	return out, Error{}
}

encode_into :: proc(buf: ^[dynamic]u8, v: Value, allocator: mem.Allocator) -> Error {
	return encode_into_depth(buf, v, allocator, 0)
}

// encode_into_depth caps recursion at MAX_DEPTH, the same bound the
// decoder enforces, so encoding a programmatically built tree cannot
// overflow the stack. Decoded values are always within the cap.
encode_into_depth :: proc(buf: ^[dynamic]u8, v: Value, allocator: mem.Allocator, depth: int) -> Error {
	if depth > MAX_DEPTH {
		return make_error(.Too_Deep, 0)
	}
	switch val in v {
	case i64:
		return encode_int(buf, val)
	case []u8:
		return encode_bytes(buf, val)
	case List:
		if !dyn_push_byte(buf, 'l') {
			return make_error(.Out_Of_Memory, 0)
		}
		for item in val.items {
			if err := encode_into_depth(buf, item, allocator, depth + 1); err.kind != .None {
				return err
			}
		}
		if !dyn_push_byte(buf, 'e') {
			return make_error(.Out_Of_Memory, 0)
		}
	case Dict:
		return encode_dict(buf, val, allocator, depth)
	}
	return Error{}
}

encode_int :: proc(buf: ^[dynamic]u8, v: i64) -> Error {
	if !dyn_push_byte(buf, 'i') {
		return make_error(.Out_Of_Memory, 0)
	}
	mag: u64 = u64(v)
	if v < 0 {
		if !dyn_push_byte(buf, '-') {
			return make_error(.Out_Of_Memory, 0)
		}
		mag = u64(-(v + 1)) + 1
	}
	if !dyn_push_u64(buf, mag) {
		return make_error(.Out_Of_Memory, 0)
	}
	if !dyn_push_byte(buf, 'e') {
		return make_error(.Out_Of_Memory, 0)
	}
	return Error{}
}

encode_bytes :: proc(buf: ^[dynamic]u8, bs: []u8) -> Error {
	if !dyn_push_u64(buf, u64(len(bs))) {
		return make_error(.Out_Of_Memory, 0)
	}
	if !dyn_push_byte(buf, ':') || !dyn_push_bytes(buf, bs) {
		return make_error(.Out_Of_Memory, 0)
	}
	return Error{}
}

encode_dict :: proc(buf: ^[dynamic]u8, d: Dict, allocator: mem.Allocator, depth: int) -> Error {
	if !dyn_push_byte(buf, 'd') {
		return make_error(.Out_Of_Memory, 0)
	}
	entries := d.entries
	sorted_copy := false
	if len(entries) > 1 {
		cp := make([]Dict_Entry, len(entries), allocator)
		copy(cp, entries)
		slice.sort_by(cp, dict_entry_less)
		entries = cp
		sorted_copy = true
	}
	defer if sorted_copy {
		delete(entries, allocator)
	}
	for entry in entries {
		if err := encode_bytes(buf, entry.key); err.kind != .None {
			return err
		}
		if err := encode_into_depth(buf, entry.value, allocator, depth + 1); err.kind != .None {
			return err
		}
	}
	if !dyn_push_byte(buf, 'e') {
		return make_error(.Out_Of_Memory, 0)
	}
	return Error{}
}

// ---- raw span scanning (no allocation) ----

// find_raw_dict_value returns the exact encoded span of the value for
// key in the top-level dict in data: the bytes a v1/v2 info hash covers
// must come from here, never from a re-encoding. The returned slice
// borrows from data.
find_raw_dict_value :: proc(data: []u8, key: string) -> ([]u8, bool) {
	if len(data) == 0 || data[0] != 'd' {
		return nil, false
	}
	pos := 1
	kb := transmute([]u8)key
	for {
		if pos >= len(data) {
			return nil, false
		}
		if data[pos] == 'e' {
			return nil, false
		}
		k, after, ok := scan_bytes(data, pos)
		if !ok {
			return nil, false
		}
		end, ok2 := skip_value(data, after, 0)
		if !ok2 {
			return nil, false
		}
		if slice.equal(k, kb) {
			return data[after:end], true
		}
		pos = end
	}
}

// scan_bytes reads a byte-string header at pos and returns its content
// slice and the offset just past it.
scan_bytes :: proc(data: []u8, pos: int) -> ([]u8, int, bool) {
	length := 0
	i := pos
	for {
		if i >= len(data) {
			return nil, 0, false
		}
		c := data[i]
		if c == ':' {
			break
		}
		if c < '0' || c > '9' {
			return nil, 0, false
		}
		digit := int(c - '0')
		if length > (max(int) - digit) / 10 {
			return nil, 0, false
		}
		length = length * 10 + digit
		i += 1
	}
	if i == pos {
		return nil, 0, false
	}
	start := i + 1
	if length > len(data) - start {
		return nil, 0, false
	}
	return data[start:start + length], start + length, true
}

// skip_value returns the offset just past the value at pos.
skip_value :: proc(data: []u8, pos: int, depth: int) -> (int, bool) {
	if pos >= len(data) {
		return 0, false
	}
	switch data[pos] {
	case 'i':
		i := pos + 1
		for i < len(data) && data[i] != 'e' {
			i += 1
		}
		if i >= len(data) {
			return 0, false
		}
		return i + 1, true
	case '0'..='9':
		_, after, ok := scan_bytes(data, pos)
		return after, ok
	case 'l':
		if depth + 1 > MAX_DEPTH {
			return 0, false
		}
		i := pos + 1
		for {
			if i >= len(data) {
				return 0, false
			}
			if data[i] == 'e' {
				return i + 1, true
			}
			nxt, ok := skip_value(data, i, depth + 1)
			if !ok {
				return 0, false
			}
			i = nxt
		}
	case 'd':
		if depth + 1 > MAX_DEPTH {
			return 0, false
		}
		i := pos + 1
		for {
			if i >= len(data) {
				return 0, false
			}
			if data[i] == 'e' {
				return i + 1, true
			}
			_, after, ok := scan_bytes(data, i)
			if !ok {
				return 0, false
			}
			nxt, ok2 := skip_value(data, after, depth + 1)
			if !ok2 {
				return 0, false
			}
			i = nxt
		}
	}
	return 0, false
}