package openapi

import njson "onaz:encoding/njson"
import "onaz:valo"
import se "onaz:valo/schema_export"

// Rendered_Param is one parameter schema cut out of the schema of a one-field object.
@(private)
Rendered_Param :: struct {
	schema:   Span,
	note:     Span,
	required: bool,
}

// gap_split cuts the first name off a gap path: "tags[]" gives ("tags", "[]") and "a.b" gives ("a", "b").
@(private)
gap_split :: proc(path: string) -> (first, rest: string) {
	for c, i in transmute([]u8)path {
		if c == '.' {
			return path[:i], path[i + 1:]
		}
		if c == '[' {
			return path[:i], path[i:]
		}
	}
	return path, ""
}

// notes_write writes the gaps of the field `name` (the object itself when name is empty) as one sentence.
// It returns false and writes nothing when there are none. A failed allocation clears ok.
@(private)
notes_write :: proc(out: ^[dynamic]u8, gaps: []se.Gap, name: string, ok: ^bool) -> bool {
	start := len(out^)
	for gap in gaps {
		first, rest := gap_split(gap.path)
		if first != name {
			continue
		}
		put_str(out, "Not fully described by the schema: " if len(out^) == start else "; ", ok)
		if len(rest) > 0 {
			put_str(out, rest, ok)
			put_str(out, ": ", ok)
		}
		put_str(out, gap.reason, ok)
	}
	if len(out^) == start {
		return false
	}
	put_chr(out, '.', ok)
	return true
}

// note_put stores the note of a field in the blob. An empty note is an empty span.
@(private)
note_put :: proc(blob: ^[dynamic]u8, gaps: []se.Gap, name: string, scratch: ^[dynamic]u8) -> (sp: Span, ok: bool) {
	ok = true
	clear(scratch)
	if !notes_write(scratch, gaps, name, &ok) {
		return {}, true
	}
	if !ok {
		return {}, false
	}
	return blob_put(blob, string(scratch[:]))
}

@(private)
render_reason :: proc(e: se.Error) -> string {
	switch e {
	case .None:
		return ""
	case .Too_Deep:
		return "the rules are nested too deep"
	case .Out_Of_Memory:
		return "out of memory"
	}
	return ""
}

// inject_notes copies schema to out and adds a description to each top-level property that has gaps.
@(private)
inject_notes :: proc(out: ^[dynamic]u8, schema: []u8, gaps: []se.Gap, tmp: ^[dynamic]u8) -> bool {
	pos := 0
	ok := true
	cur := njson.cursor_init(schema)
	keys := make([dynamic]u8, 0, 0, out.allocator)
	defer delete(keys)
	found, ferr := njson.cursor_find_field(&cur, "properties", &keys)
	if ferr.code != .None {
		return false
	}
	if found {
		if njson.cursor_enter_object(&cur).code != .None {
			return false
		}
		first := true
		for {
			key, more, kerr := njson.cursor_next_field(&cur, &first, &keys)
			if kerr.code != .None {
				return false
			}
			if !more {
				break
			}
			raw, rerr := njson.cursor_read_raw(&cur)
			if rerr.code != .None {
				return false
			}
			clear(tmp)
			if !notes_write(tmp, gaps, key, &ok) {
				continue
			}
			at := int(uintptr(raw_data(raw)) - uintptr(raw_data(schema))) + 1
			if _, aerr := append(out, ..schema[pos:at]); aerr != nil {
				return false
			}
			pos = at
			s := se.state_init(out, {}, nil)
			se.put(&s, `"description":`)
			se.put_json_string(&s, string(tmp[:]))
			if len(raw) > 1 && raw[1] != '}' {
				se.put_byte(&s, ',')
			}
			failed := s.err != .None
			se.state_destroy(&s)
			if failed {
				return false
			}
		}
	}
	if _, aerr := append(out, ..schema[pos:]); aerr != nil {
		return false
	}
	return ok
}

// render_object writes the object schema of fields to the blob, with the notes of its gaps.
// list wraps it in an array. The note of gaps that belong to no field is returned as note.
@(private)
render_object :: proc(blob: ^[dynamic]u8, fields: []valo.Field, list: bool) -> (schema, note: Span, reason: string) {
	alloc := blob.allocator
	buf := make([dynamic]u8, 0, 0, alloc)
	out := make([dynamic]u8, 0, 0, alloc)
	tmp := make([dynamic]u8, 0, 0, alloc)
	gaps := make([dynamic]se.Gap, 0, 0, alloc)
	defer {
		delete(buf)
		delete(out)
		delete(tmp)
		se.gaps_destroy(&gaps)
	}
	if err := se.write_schema(&buf, fields, {}, &gaps); err != .None {
		return {}, {}, render_reason(err)
	}
	ok := true
	if list {
		put_str(&out, `{"type":"array","items":`, &ok)
	}
	if !ok || !inject_notes(&out, buf[:], gaps[:], &tmp) {
		return {}, {}, "out of memory"
	}
	if list {
		put_chr(&out, '}', &ok)
	}
	if !ok {
		return {}, {}, "out of memory"
	}
	if schema, ok = blob_put(blob, string(out[:])); !ok {
		return {}, {}, "out of memory"
	}
	if note, ok = note_put(blob, gaps[:], "", &tmp); !ok {
		return {}, {}, "out of memory"
	}
	return schema, note, ""
}

// render_param writes the schema of one query, header or path field to the blob.
@(private)
render_param :: proc(blob: ^[dynamic]u8, field: valo.Field) -> (r: Rendered_Param, reason: string) {
	alloc := blob.allocator
	buf := make([dynamic]u8, 0, 0, alloc)
	tmp := make([dynamic]u8, 0, 0, alloc)
	keys := make([dynamic]u8, 0, 0, alloc)
	gaps := make([dynamic]se.Gap, 0, 0, alloc)
	defer {
		delete(buf)
		delete(tmp)
		delete(keys)
		se.gaps_destroy(&gaps)
	}
	one := [1]valo.Field{field}
	if err := se.write_schema(&buf, one[:], {}, &gaps); err != .None {
		return {}, render_reason(err)
	}
	cur := njson.cursor_init(buf[:])
	found, ferr := njson.cursor_find_field(&cur, "properties", &keys)
	if !found || ferr.code != .None || njson.cursor_enter_object(&cur).code != .None {
		return {}, "the rule could not be written as a schema"
	}
	first := true
	_, more, kerr := njson.cursor_next_field(&cur, &first, &keys)
	if !more || kerr.code != .None {
		return {}, "the rule could not be written as a schema"
	}
	raw, rerr := njson.cursor_read_raw(&cur)
	if rerr.code != .None {
		return {}, "the rule could not be written as a schema"
	}
	ok: bool
	if r.schema, ok = blob_put(blob, string(raw)); !ok {
		return {}, "out of memory"
	}
	if r.note, ok = note_put(blob, gaps[:], field.name, &tmp); !ok {
		return {}, "out of memory"
	}
	req := njson.cursor_init(buf[:])
	rfound, rerr2 := njson.cursor_find_field(&req, "required", &keys)
	if rerr2.code != .None {
		return {}, "out of memory"
	}
	if rfound {
		if njson.cursor_enter_array(&req).code != .None {
			return {}, "out of memory"
		}
		f2 := true
		has, eerr := njson.cursor_next_elem(&req, &f2)
		if eerr.code != .None {
			return {}, "out of memory"
		}
		r.required = has
	}
	return r, ""
}
