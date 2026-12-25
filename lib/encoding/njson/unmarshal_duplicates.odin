// Duplicate-key state for direct struct unmarshaling.
package njson

import "onaz:encoding/codec"

// field_key_pos finds the key that starts at or after field_start, for error positions.
@(private, require_results)
field_key_pos :: proc(src: []u8, field_start: int) -> int {
	c := Cursor{src = src, pos = field_start, max_depth = DEFAULT_MAX_DEPTH}
	cursor_skip_ws(&c)
	if c.pos < len(src) && src[c.pos] == ',' {
		c.pos += 1
		cursor_skip_ws(&c)
	}
	return c.pos
}

// Field_Seen marks fields below the decode hint that were skipped; any other
// field below the hint was already decoded. extra covers fields from 64 up.
@(private) Field_Seen :: struct {
	gaps:  u64,
	extra: [^]u64,
}

// struct_gap_ensure_extra allocates the marks for structs wider than 64 fields.
@(private, require_results) struct_gap_ensure_extra :: proc(
	u: ^Unmarshal_Ctx,
	seen: ^Field_Seen,
	fields: []codec.Struct_Field_Meta,
) -> bool {
	if seen.extra != nil { return true }
	words := (len(fields) + 63) / 64 - 1
	if words <= 0 { return true }
	heap, aerr := make([]u64, words, u.alloc)
	if aerr != nil { return false }
	if u.wide_seen.allocator.procedure == nil { u.wide_seen.allocator = u.alloc }
	if _, append_err := append(&u.wide_seen, heap); append_err != nil {
		delete(heap, u.alloc)
		return false
	}
	seen.extra = raw_data(heap)
	return true
}

// struct_gap_add records that field idx was skipped and may still appear.
@(private) struct_gap_add :: #force_inline proc(seen: ^Field_Seen, idx: int) {
	if idx < 64 {
		seen.gaps |= u64(1) << uint(idx)
		return
	}
	seen.extra[(idx >> 6) - 1] |= u64(1) << uint(idx & 63)
}

// struct_gap_has reports whether field idx was skipped and not decoded since.
@(private, require_results) struct_gap_has :: #force_inline proc(
	seen: ^Field_Seen,
	idx: int,
) -> bool {
	if idx < 64 {
		return (seen.gaps & (u64(1) << uint(idx))) != 0
	}
	if seen.extra == nil { return false }
	word := (idx >> 6) - 1
	return (seen.extra[word] & (u64(1) << uint(idx & 63))) != 0
}
