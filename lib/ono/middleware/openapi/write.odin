package openapi

import se "onaz:valo/schema_export"

// Doc_Writer writes the document. It keeps the JSON writer of schema_export, so every text is
// escaped in one place, and remembers which shared schemas the answers use.
@(private)
Doc_Writer :: struct {
	s:               se.State,
	d:               ^Openapi_Docs,
	ok:              bool, // Cleared when a scratch buffer could not grow. The document is then not used.
	problem_used:    bool,
	validation_used: bool,
}

// Internal: the problem+json media type of validation error answers in the document.
PROBLEM_TYPE :: "application/problem+json"

// key_str writes `,"name":` with the name escaped. The comma is left out for the first key.
@(private)
key_str :: proc(s: ^se.State, first: ^bool, name: string) {
	if !first^ {
		se.put_byte(s, ',')
	}
	first^ = false
	se.put_json_string(s, name)
	se.put_byte(s, ':')
}

@(private)
put_u16 :: proc(s: ^se.State, v: u16) {
	se.put_i128(s, i128(v))
}

// status_text returns the usual name of a status, for an answer that has no description.
@(private)
status_text :: proc(code: u16) -> string {
	switch code {
	case 200: return "OK"
	case 201: return "Created"
	case 202: return "Accepted"
	case 204: return "No Content"
	case 301: return "Moved Permanently"
	case 302: return "Found"
	case 304: return "Not Modified"
	case 400: return "Bad Request"
	case 401: return "Unauthorized"
	case 403: return "Forbidden"
	case 404: return "Not Found"
	case 405: return "Method Not Allowed"
	case 409: return "Conflict"
	case 413: return "Content Too Large"
	case 415: return "Unsupported Media Type"
	case 422: return "Unprocessable Content"
	case 429: return "Too Many Requests"
	case 500: return "Internal Server Error"
	case 503: return "Service Unavailable"
	}
	return "Answer"
}

// put_content writes `"content":{type:{"schema":...}}` where the schema is raw JSON.
@(private)
put_content :: proc(w: ^Doc_Writer, first: ^bool, content_type: string, schema: string) {
	key_str(&w.s, first, "content")
	se.put_byte(&w.s, '{')
	inner := true
	key_str(&w.s, &inner, content_type)
	se.put(&w.s, `{"schema":`)
	se.put(&w.s, schema)
	se.put(&w.s, `}}`)
}

// write_param writes one parameter object. schema is raw JSON, and note is plain text or empty.
@(private)
write_param :: proc(w: ^Doc_Writer, name, place: string, required: bool, note, schema: string) {
	first := true
	se.put_byte(&w.s, '{')
	key_str(&w.s, &first, "name")
	se.put_json_string(&w.s, name)
	key_str(&w.s, &first, "in")
	se.put_json_string(&w.s, place)
	key_str(&w.s, &first, "required")
	se.put(&w.s, "true" if required else "false")
	if len(note) > 0 {
		key_str(&w.s, &first, "description")
		se.put_json_string(&w.s, note)
	}
	key_str(&w.s, &first, "schema")
	se.put(&w.s, schema)
	se.put_byte(&w.s, '}')
}

// write_problem_answer writes one answer whose body is a problem object.
@(private)
write_problem_answer :: proc(w: ^Doc_Writer, first: ^bool, status: u16, text: string) {
	ref := "Problem"
	if status == 422 {
		ref = "Validation_Problem"
		w.validation_used = true
	} else {
		w.problem_used = true
	}
	put_status_key(&w.s, first, status)
	se.put(&w.s, `{"description":`)
	se.put_json_string(&w.s, text)
	se.put(&w.s, `,"content":{"application/problem+json":{"schema":{"$ref":"#/components/schemas/`)
	se.put(&w.s, ref)
	se.put(&w.s, `"}}}}`)
}

// put_status_key writes a status as a quoted key of a responses object.
@(private)
put_status_key :: proc(s: ^se.State, first: ^bool, status: u16) {
	if !first^ {
		se.put_byte(s, ',')
	}
	first^ = false
	se.put_byte(s, '"')
	se.put_i128(s, i128(status))
	se.put(s, `":`)
}

// answer_described tells whether the entry describes an answer with this status.
@(private)
answer_described :: proc(d: ^Openapi_Docs, e: ^Doc_Entry, status: u16) -> bool {
	for a in d.answers[e.answers.first:e.answers.first + e.answers.count] {
		if a.status == status {
			return true
		}
	}
	return false
}

// write_responses writes the responses object: the described answers, then the problem answers of checked input.
@(private)
write_responses :: proc(w: ^Doc_Writer, e: ^Doc_Entry) {
	d := w.d
	blob := d.blob[:]
	has_body := e != nil && e.body.len > 0
	has_input := e != nil && e.params.count > 0
	first := true
	se.put_byte(&w.s, '{')
	described := d.answers[e.answers.first:e.answers.first + e.answers.count] if e != nil else nil
	for a in described {
		put_status_key(&w.s, &first, a.status)
		se.put(&w.s, `{"description":`)
		text := span_str(blob, a.description)
		se.put_json_string(&w.s, text if len(text) > 0 else status_text(a.status))
		if a.schema.len > 0 {
			se.put_byte(&w.s, ',')
			one := true
			put_content(w, &one, span_str(blob, a.content_type), span_str(blob, a.schema))
		}
		se.put_byte(&w.s, '}')
	}
	if len(described) == 0 {
		key_str(&w.s, &first, "default")
		se.put(&w.s, `{"description":"The answer is not described."}`)
	}
	if has_body && !answer_described(d, e, 400) {
		write_problem_answer(w, &first, 400, "The body is not valid JSON.")
	}
	if has_body && !answer_described(d, e, 415) {
		write_problem_answer(w, &first, 415, "The content type is not the one the route accepts.")
	}
	if (has_body || has_input) && !answer_described(d, e, 422) {
		write_problem_answer(w, &first, 422, "A rule is broken. The errors say where.")
	}
	se.put_byte(&w.s, '}')
}

// write_problem_schemas writes the shared schemas that the answers used.
@(private)
write_problem_schemas :: proc(w: ^Doc_Writer) {
	first := true
	se.put_byte(&w.s, '{')
	if w.problem_used {
		key_str(&w.s, &first, "Problem")
		se.put(&w.s, `{"type":"object","required":["title","status"],"properties":{"title":{"type":"string"},"status":{"type":"integer"}}}`)
	}
	if w.validation_used {
		key_str(&w.s, &first, "Validation_Problem")
		se.put(&w.s, `{"type":"object","required":["title","status","errors"],"properties":{"title":{"type":"string"},"status":{"type":"integer"},`)
		se.put(&w.s, `"errors":{"type":"array","items":{"type":"object","required":["path","code","message"],"properties":{`)
		se.put(&w.s, `"path":{"type":"string"},"code":{"type":"string"},"message":{"type":"string"},"min":{"type":"number"},"max":{"type":"number"}}}}}}`)
	}
	se.put_byte(&w.s, '}')
}
