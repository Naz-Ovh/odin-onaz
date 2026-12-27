package openapi

import se "onaz:valo/schema_export"

// path_param_find returns the described path parameter of an entry with this name.
@(private)
path_param_find :: proc(d: ^Openapi_Docs, e: ^Doc_Entry, name: string) -> (p: Doc_Param, found: bool) {
	if e == nil {
		return {}, false
	}
	for q in d.params[e.params.first:e.params.first + e.params.count] {
		if q.place == .Path && span_str(d.blob[:], q.name) == name {
			return q, true
		}
	}
	return {}, false
}

// write_path_param writes one path parameter. The schema is the described one or plain text, plus
// the rule of the route as a pattern. sch and note are scratch buffers.
@(private)
write_path_param :: proc(w: ^Doc_Writer, e: ^Doc_Entry, p: Path_Param, sch, note: ^[dynamic]u8) {
	blob := w.d.blob[:]
	clear(sch)
	clear(note)
	s := se.state_init(sch, {}, nil)
	defer se.state_destroy(&s)
	described, has := path_param_find(w.d, e, p.name)
	if has {
		if len(p.rule) > 0 {
			se.put(&s, `{"allOf":[`)
			se.put(&s, span_str(blob, described.schema))
			se.put(&s, `,{"pattern":`)
		} else {
			se.put(&s, span_str(blob, described.schema))
		}
	} else {
		se.put(&s, `{"type":"string"`)
		if len(p.rule) > 0 {
			se.put(&s, `,"pattern":`)
		}
	}
	if len(p.rule) > 0 {
		pat := make([dynamic]u8, 0, len(p.rule) + 8, sch.allocator)
		defer delete(pat)
		put_str(&pat, "^(?:", &w.ok)
		put_str(&pat, p.rule, &w.ok)
		put_str(&pat, ")$", &w.ok)
		se.put_json_string(&s, string(pat[:]))
		se.put(&s, `}]}` if has else `}`)
	} else if !has {
		se.put_byte(&s, '}')
	}
	if s.err != .None {
		w.ok = false
	}
	if has && described.note.len > 0 {
		put_str(note, span_str(blob, described.note), &w.ok)
	}
	if p.shown != p.name {
		if len(note^) > 0 {
			put_chr(note, ' ', &w.ok)
		}
		put_str(note, "The route calls it ", &w.ok)
		put_str(note, p.name, &w.ok)
		put_chr(note, '.', &w.ok)
	}
	extra := ""
	switch p.kind {
	case .One:
	case .Middle_Star:
		extra = "Takes one segment of the path (the route has a * here)."
	case .Rest:
		extra = "Takes the rest of the path, slashes included."
	}
	if len(extra) > 0 {
		if len(note^) > 0 {
			put_chr(note, ' ', &w.ok)
		}
		put_str(note, extra, &w.ok)
	}
	write_param(w, p.shown, "path", true, string(note[:]), string(sch[:]))
}

// write_parameters writes the parameters array: path parameters first, then query and header ones.
@(private)
write_parameters :: proc(w: ^Doc_Writer, first: ^bool, e: ^Doc_Entry, params: []Path_Param, sch, note: ^[dynamic]u8) {
	d := w.d
	blob := d.blob[:]
	others := 0
	if e != nil {
		for q in d.params[e.params.first:e.params.first + e.params.count] {
			if q.place != .Path {
				others += 1
			}
		}
	}
	if len(params) + others == 0 {
		return
	}
	key_str(&w.s, first, "parameters")
	se.put_byte(&w.s, '[')
	n := 0
	for p in params {
		if n > 0 {
			se.put_byte(&w.s, ',')
		}
		n += 1
		write_path_param(w, e, p, sch, note)
	}
	if e != nil {
		for q in d.params[e.params.first:e.params.first + e.params.count] {
			if q.place == .Path {
				continue
			}
			if n > 0 {
				se.put_byte(&w.s, ',')
			}
			n += 1
			place := "query" if q.place == .Query else "header"
			write_param(w, span_str(blob, q.name), place, q.required, span_str(blob, q.note), span_str(blob, q.schema))
		}
	}
	se.put_byte(&w.s, ']')
}

// write_operation writes one operation object. e is nil for a route that no describe call names.
// dropped are the names of the optional parameters that this path variant leaves out.
@(private)
write_operation :: proc(w: ^Doc_Writer, e: ^Doc_Entry, params: []Path_Param, dropped: []Path_Param, sch, note: ^[dynamic]u8) {
	d := w.d
	blob := d.blob[:]
	first := true
	se.put_byte(&w.s, '{')
	if e != nil {
		if e.tags.len > 0 {
			key_str(&w.s, &first, "tags")
			se.put(&w.s, span_str(blob, e.tags))
		}
		if e.summary.len > 0 {
			key_str(&w.s, &first, "summary")
			se.put_json_string(&w.s, span_str(blob, e.summary))
		}
		if e.description.len > 0 {
			key_str(&w.s, &first, "description")
			se.put_json_string(&w.s, span_str(blob, e.description))
		}
		if e.id.len > 0 {
			key_str(&w.s, &first, "operationId")
			id := make([dynamic]u8, 0, int(e.id.len) + 32, sch.allocator)
			defer delete(id)
			put_str(&id, span_str(blob, e.id), &w.ok)
			for p, i in dropped {
				put_str(&id, "_without_" if i == 0 else "_", &w.ok)
				put_str(&id, p.name, &w.ok)
			}
			se.put_json_string(&w.s, string(id[:]))
		}
		if e.deprecated {
			key_str(&w.s, &first, "deprecated")
			se.put(&w.s, "true")
		}
	}
	write_parameters(w, &first, e, params, sch, note)
	if e != nil && e.body.len > 0 {
		key_str(&w.s, &first, "requestBody")
		se.put_byte(&w.s, '{')
		inner := true
		key_str(&w.s, &inner, "required")
		se.put(&w.s, "false" if e.body_optional else "true")
		if e.body_note.len > 0 {
			key_str(&w.s, &inner, "description")
			se.put_json_string(&w.s, span_str(blob, e.body_note))
		}
		ct := span_str(blob, e.body_type)
		put_content(w, &inner, ct if len(ct) > 0 else "application/json", span_str(blob, e.body))
		se.put_byte(&w.s, '}')
	}
	key_str(&w.s, &first, "responses")
	write_responses(w, e)
	if e != nil && e.security.count > 0 {
		key_str(&w.s, &first, "security")
		se.put_byte(&w.s, '[')
		for sp, i in d.names[e.security.first:e.security.first + e.security.count] {
			if i > 0 {
				se.put_byte(&w.s, ',')
			}
			se.put_byte(&w.s, '{')
			se.put_json_string(&w.s, span_str(blob, sp))
			se.put(&w.s, `:[]}`)
		}
		se.put_byte(&w.s, ']')
	}
	se.put_byte(&w.s, '}')
}
