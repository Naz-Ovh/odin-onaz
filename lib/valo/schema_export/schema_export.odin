// JSON Schema (draft 2020-12) export of `valo` rules, so API documents match what the server accepts.
package schema_export

import "onaz:valo"

// Options selects how the parser that uses the rules is run.
Options :: struct {
	// strict: the parser runs with `.Strict`, so unknown fields are refused.
	strict:   bool,
	// rune_len: the parser runs with `.Rune_Len`, so length steps count code points.
	rune_len: bool,
}

// Gap names a rule that JSON Schema cannot say and where it is.
Gap :: struct {
	// path is owned by the gaps array; free it with `gaps_destroy`.
	path:   string,
	// reason is a static text.
	reason: string,
}

// Error is the reason an export stopped.
Error :: enum {
	None,
	Too_Deep,
	Out_Of_Memory,
}

// write_schema appends one object schema for the fields to dst, in field order.
// On an error dst is cut back to its old length. Gaps found before the error stay in `gaps`.
@(require_results)
write_schema :: proc(
	dst: ^[dynamic]u8,
	fields: []valo.Field,
	opts := Options{},
	gaps: ^[dynamic]Gap = nil,
) -> Error {
	start := len(dst^)
	s := state_init(dst, opts, gaps)
	defer state_destroy(&s)
	write_object(&s, fields, opts.strict, false)
	if s.err != .None {
		if err := resize(dst, start); err != nil {
			return .Out_Of_Memory
		}
	}
	return s.err
}

// schema returns the object schema for the fields as one string owned by the caller.
@(require_results)
schema :: proc(
	fields: []valo.Field,
	opts := Options{},
	allocator := context.allocator,
) -> (json: string, err: Error) {
	buf, merr := make([dynamic]u8, 0, 256, allocator)
	if merr != nil {
		return "", .Out_Of_Memory
	}
	if werr := write_schema(&buf, fields, opts); werr != .None {
		delete(buf)
		return "", werr
	}
	return string(buf[:]), .None
}

// gaps_destroy frees every gap path and the gaps array itself.
gaps_destroy :: proc(gaps: ^[dynamic]Gap) {
	if gaps == nil {
		return
	}
	for gap in gaps^ {
		delete(gap.path, gaps.allocator)
	}
	delete(gaps^)
	gaps^ = nil
}
