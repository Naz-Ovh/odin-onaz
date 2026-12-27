package ono

import "base:intrinsics"
import "core:fmt"
import "core:strings"
import "onaz:valo"
import se "onaz:valo/schema_export"

// describe adds the OpenAPI text of one route. The pattern is the one of the route, and on a group it
// is joined with the prefix as for the route. A problem (an unknown method or pattern, a route
// described twice, an id used twice, a param that the pattern has not) is noted for app_error.
// All text and rules are copied, so the rules may live on the stack. A route that does not exist is found at start.
describe :: proc(a: ^App($S), method, pattern: string, doc: Route_Doc) -> bool {
	root := app_root(a)
	if root == nil || a._bad {
		return false
	}
	if !app_writable(root, "describe", pattern) {
		return false
	}
	final_pattern := pattern
	builder: strings.Builder
	joined := false
	if a._root != nil && a._group_id >= 0 {
		builder = strings.builder_make(root.allocator)
		final_pattern, joined = join_group_pattern(a.prefix, pattern, &builder)
	}
	defer if joined {
		strings.builder_destroy(&builder)
	}
	label_buf: [200]u8
	label := fmt.bprintf(label_buf[:], "%s %s", method, final_pattern)
	if a._host > 0 {
		app_note(root, "describe", label, "routes of a host are not part of the OpenAPI document")
		return false
	}
	d := docs_get(root)
	if d == nil {
		app_note(root, "describe", label, "out of memory")
		return false
	}
	if reason := docs_add(d, method, final_pattern, doc); len(reason) > 0 {
		app_note(root, "describe", label, reason)
		return false
	}
	return true
}

// pattern_has_param tells whether a pattern has a `:name` or a trailing `*name` of this name.
@(private)
pattern_has_param :: proc(pattern, name: string) -> bool {
	start := 1
	has := len(pattern) > 1
	for has {
		text, next, more := advance_segment(pattern, start)
		seg, _ := parse_segment(text, more)
		if (seg.kind == .Param || seg.kind == .Wild) && seg.name == name {
			return true
		}
		start = next
		has = more
	}
	return false
}

// docs_add checks one describe call, copies it into the documents and returns "" or the reason it was refused.
@(private)
docs_add :: proc(d: ^Openapi_Docs, method, pattern: string, doc: Route_Doc) -> string {
	mask := method_mask(method)
	if mask == 0 {
		if !method_name_valid(method) {
			return "the method is not an HTTP token"
		}
		return "OpenAPI has no operation for this method"
	}
	if _, perr := validate_pattern(pattern); perr != .None {
		return pattern_error_text(perr)
	}
	bit := u8(intrinsics.count_trailing_zeros(mask))
	for e in d.entries {
		if e.bit == bit && span_str(d.blob[:], e.pattern) == pattern {
			return "this route is described twice"
		}
		if len(doc.id) > 0 && span_str(d.blob[:], e.id) == doc.id {
			return "the id is used by another route"
		}
	}
	for ans, i in doc.answers {
		if ans.status < 100 || ans.status > 599 {
			return "an answer has a status outside 100 to 599"
		}
		for other in doc.answers[:i] {
			if other.status == ans.status {
				return "two answers have the same status"
			}
		}
	}
	mark := docs_mark(d)
	e := Doc_Entry{bit = bit, deprecated = doc.deprecated, hidden = doc.hidden, body_optional = doc.body_optional}
	if reason := entry_fill(d, &e, pattern, doc); len(reason) > 0 {
		docs_rollback(d, mark)
		return reason
	}
	if _, err := append(&d.entries, e); err != nil {
		docs_rollback(d, mark)
		return "out of memory"
	}
	return ""
}

// entry_fill copies the text of doc into the pools and sets the spans of e.
@(private)
entry_fill :: proc(d: ^Openapi_Docs, e: ^Doc_Entry, pattern: string, doc: Route_Doc) -> string {
	ok := true
	put :: proc(blob: ^[dynamic]u8, text: string, ok: ^bool) -> Span {
		sp, pok := blob_put(blob, text)
		ok^ = ok^ && pok
		return sp
	}
	e.pattern = put(&d.blob, pattern, &ok)
	e.id = put(&d.blob, doc.id, &ok)
	e.summary = put(&d.blob, doc.summary, &ok)
	e.description = put(&d.blob, doc.description, &ok)
	e.body_type = put(&d.blob, doc.body_type, &ok)
	if !ok {
		return "out of memory"
	}
	if len(doc.tags) > 0 {
		tags: [dynamic]u8
		tags.allocator = d.allocator
		defer delete(tags)
		s := se.state_init(&tags, {}, nil)
		defer se.state_destroy(&s)
		se.put_byte(&s, '[')
		for tag, i in doc.tags {
			if i > 0 {
				se.put_byte(&s, ',')
			}
			se.put_json_string(&s, tag)
		}
		se.put_byte(&s, ']')
		if s.err != .None {
			return "out of memory"
		}
		e.tags = put(&d.blob, string(tags[:]), &ok)
	}
	e.params.first = u32(len(d.params))
	if reason := params_fill(d, doc.params, .Path, pattern); len(reason) > 0 {
		return reason
	}
	if reason := params_fill(d, doc.query, .Query, pattern); len(reason) > 0 {
		return reason
	}
	if reason := params_fill(d, doc.headers, .Header, pattern); len(reason) > 0 {
		return reason
	}
	e.params.count = u32(len(d.params)) - e.params.first
	if len(doc.body) > 0 {
		reason: string
		e.body, e.body_note, reason = render_object(&d.blob, doc.body, false)
		if len(reason) > 0 {
			return reason
		}
	}
	if reason := answers_fill(d, e, doc.answers); len(reason) > 0 {
		return reason
	}
	e.security.first = u32(len(d.names))
	for name in doc.security {
		sp, pok := blob_put(&d.blob, name)
		if !pok {
			return "out of memory"
		}
		if _, err := append(&d.names, sp); err != nil {
			return "out of memory"
		}
	}
	e.security.count = u32(len(doc.security))
	return ""
}

// params_fill renders each field of one place as a parameter.
@(private)
params_fill :: proc(d: ^Openapi_Docs, fields: []valo.Field, place: Param_Place, pattern: string) -> string {
	for f, i in fields {
		if len(f.name) == 0 {
			return "a parameter has no name"
		}
		if f.target != nil {
			return "a parameter rule has a target; use rules only, such as valo.str(\"name\", ...)"
		}
		if place == .Path && !pattern_has_param(pattern, f.name) {
			return "a described path parameter is not in the pattern"
		}
		for other in fields[:i] {
			if other.name == f.name {
				return "a parameter is described twice"
			}
		}
		r, reason := render_param(&d.blob, f)
		if len(reason) > 0 {
			return reason
		}
		name, ok := blob_put(&d.blob, f.name)
		if !ok {
			return "out of memory"
		}
		p := Doc_Param{place = place, required = r.required || place == .Path, name = name, schema = r.schema, note = r.note}
		if _, err := append(&d.params, p); err != nil {
			return "out of memory"
		}
	}
	return ""
}

// answers_fill renders the answers of a route.
@(private)
answers_fill :: proc(d: ^Openapi_Docs, e: ^Doc_Entry, answers: []Answer_Doc) -> string {
	e.answers.first = u32(len(d.answers))
	for ans in answers {
		a := Doc_Answer{status = ans.status}
		ok: bool
		description := ans.description
		note: Span
		joined: string
		defer delete(joined, d.allocator)
		if len(ans.body) > 0 {
			reason: string
			a.schema, note, reason = render_object(&d.blob, ans.body, ans.list)
			if len(reason) > 0 {
				return reason
			}
			if note.len > 0 {
				// Gaps of no field go to the description of the answer, as for the body of a request.
				base := description if len(description) > 0 else status_text(ans.status)
				text, jerr := strings.concatenate({base, " ", span_str(d.blob[:], note)}, d.allocator)
				if jerr != nil {
					return "out of memory"
				}
				joined = text
				description = joined
			}
		}
		if a.description, ok = blob_put(&d.blob, description); !ok {
			return "out of memory"
		}
		if len(ans.body) > 0 {
			ct := ans.content_type if len(ans.content_type) > 0 else "application/json"
			if a.content_type, ok = blob_put(&d.blob, ct); !ok {
				return "out of memory"
			}
		}
		if _, err := append(&d.answers, a); err != nil {
			return "out of memory"
		}
	}
	e.answers.count = u32(len(d.answers)) - e.answers.first
	return ""
}
