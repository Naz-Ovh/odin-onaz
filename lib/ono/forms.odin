package ono

import ono_request "onaz:ono/request"
import "onaz:net/http/multipart"
import "onaz:valo"
// MAX_QUERY_PAIRS caps the pairs query, query_all and valid_query read, in pairs.
MAX_QUERY_PAIRS :: 256

// MAX_FORM_PAIRS caps the text fields of one parsed form. Over it valid_form answers 413.
MAX_FORM_PAIRS :: 1024

// MAX_FORM_PARTS caps the parts of one multipart form. Over it valid_form answers 413.
MAX_FORM_PARTS :: 1024

// MAX_FIELD_NAME caps a query, form or param name length, in bytes.
MAX_FIELD_NAME :: 256

// Form_File is one uploaded file part of a form. name is the file name the client sent.
// content_type and data are empty when the part had none. data points into the request body.
Form_File :: ono_request.Form_File

@(private)
Form_File_Entry :: ono_request.Form_File_Entry

// Form_State is the parsed form of one request.
// It lives in the request arena, is allocated on first use and is read once per request.
@(private)
Form_State :: ono_request.Form_State

// form_state_fail records a parse failure in the form state.
@(private)
form_state_fail :: proc(s: ^Form_State, status: u16, code: valo.Code, path, message: string) {
	s.status = status
	s.issue = valo.Issue{path = path, code = code, message = message}
}

// media_type_is compares the media type of a Content-Type value without its parameters.
@(private)
media_type_is :: proc(content_type, want: string) -> bool {
	end := len(content_type)
	for i in 0 ..< len(content_type) {
		if content_type[i] == ';' {
			end = i
			break
		}
	}
	mt := content_type[:end]
	start := 0
	finish := len(mt)
	for start < finish && (mt[start] == ' ' || mt[start] == '\t') {
		start += 1
	}
	for finish > start && (mt[finish - 1] == ' ' || mt[finish - 1] == '\t') {
		finish -= 1
	}
	return eq_ci_ascii(mt[start:finish], want)
}

// parse_urlencoded_form parses an application/x-www-form-urlencoded body once into the request arena.
@(private)
parse_urlencoded_form :: proc(c: ^Request, s: ^Form_State) {
	body := transmute(string)c.body
	pairs: [dynamic]valo.Pair
	pairs.allocator = c.arena
	pos := 0
	for {
		seg, found := query_segment(body, &pos)
		if !found {
			break
		}
		if len(pairs) >= MAX_FORM_PAIRS {
			form_state_fail(s, 413, .Too_Many_Items, "", "too many form fields")
			return
		}
		raw_name, raw_value := split_query_pair(seg)
		if len(raw_name) > MAX_FIELD_NAME {
			form_state_fail(s, 413, .Too_Long, "", "field name is too long")
			return
		}
		name := raw_name
		if decoded, dok := url_decode(c, raw_name, true); dok {
			name = decoded
		}
		value := raw_value
		if decoded, dok := url_decode(c, raw_value, true); dok {
			value = decoded
		}
		if _, aerr := append(&pairs, valo.Pair{key = name, value = value}); aerr != nil {
			form_state_fail(s, 500, .Out_Of_Memory, "", "out of memory")
			return
		}
	}
	s.pairs = pairs[:]
}

// parse_multipart_form parses a multipart/form-data body once into the request arena.
@(private)
parse_multipart_form :: proc(c: ^Request, s: ^Form_State) {
	content_type := req_header(c, "Content-Type")
	boundary, ok := multipart.parse_content_type_boundary(content_type)
	if !ok {
		form_state_fail(s, 400, .Syntax, "", "invalid multipart boundary")
		return
	}
	form, perr := multipart.parse_all(c.body, boundary, multipart.Limits{max_parts = MAX_FORM_PARTS}, c.arena)
	if perr != .None {
		switch perr {
		case .None:
			return
		case .Limit_Exceeded:
			form_state_fail(s, 413, .Too_Many_Items, "", "too many form parts")
		case .Out_Of_Memory:
			form_state_fail(s, 500, .Out_Of_Memory, "", "out of memory")
		case .Invalid_Boundary, .Invalid_Header, .Malformed, .Buffer_Too_Small, .Eof:
			form_state_fail(s, 400, .Syntax, "", "invalid multipart form")
		}
		return
	}
	pairs: [dynamic]valo.Pair
	pairs.allocator = c.arena
	files: [dynamic]Form_File_Entry
	files.allocator = c.arena
	for part in form.parts {
		if len(part.name) > MAX_FIELD_NAME {
			form_state_fail(s, 413, .Too_Long, "", "field name is too long")
			return
		}
		if len(part.filename) == 0 {
			if len(pairs) >= MAX_FORM_PAIRS {
				form_state_fail(s, 413, .Too_Many_Items, "", "too many form fields")
				return
			}
			if _, aerr := append(&pairs, valo.Pair{key = part.name, value = transmute(string)part.body}); aerr != nil {
				form_state_fail(s, 500, .Out_Of_Memory, "", "out of memory")
				return
			}
		} else {
			entry := Form_File_Entry{
				field = part.name,
				file = Form_File{
					name = part.filename,
					content_type = part.content_type,
					data = part.body,
				},
			}
			if _, aerr := append(&files, entry); aerr != nil {
				form_state_fail(s, 500, .Out_Of_Memory, "", "out of memory")
				return
			}
		}
	}
	s.pairs = pairs[:]
	s.files = files[:]
}

// form_state parses the form of a request at most once and keeps it in the request arena.
@(private)
form_state :: proc(c: ^Request) -> ^Form_State {
	if c == nil || c._form != nil {
		return c._form if c != nil else nil
	}
	s, aerr := new(Form_State, c.arena)
	if aerr != nil {
		return nil
	}
	c._form = s
	content_type := req_header(c, "Content-Type")
	switch {
	case media_type_is(content_type, "application/x-www-form-urlencoded"):
		parse_urlencoded_form(c, s)
	case media_type_is(content_type, "multipart/form-data"):
		parse_multipart_form(c, s)
	case:
		form_state_fail(s, 415, .Wrong_Type, "", "content type must be a form type")
	}
	return s
}

// form_value returns the first text field of a urlencoded or multipart form with name, and whether it exists.
// Fails: false when the form cannot be parsed (wrong Content-Type, over a limit, malformed) or name is absent.
// Memory: points into the body or request arena; valid until the request ends. Copy it to keep it.
// See: form_all, form_file, valid_form
form_value :: proc(c: ^Ctx($S), name: string) -> (string, bool) {
	s := form_state(c)
	if s == nil || s.status != 0 {
		return "", false
	}
	for p in s.pairs {
		if p.key == name {
			return p.value, true
		}
	}
	return "", false
}

// form_all returns every text field value with name, in order, or nil when none or unparsable.
// Memory: the slice and its texts live in the request arena until the request ends.
// See: form_value, form_file, valid_form
form_all :: proc(c: ^Ctx($S), name: string) -> []string {
	s := form_state(c)
	if s == nil || s.status != 0 {
		return nil
	}
	count := 0
	for p in s.pairs {
		if p.key == name {
			count += 1
		}
	}
	if count == 0 {
		return nil
	}
	out, aerr := make([]string, count, c.arena)
	if aerr != nil {
		return nil
	}
	idx := 0
	for p in s.pairs {
		if p.key == name {
			out[idx] = p.value
			idx += 1
		}
	}
	return out
}

// form_file returns the first file part under field name, and whether there is one.
// Fails: false when the form cannot be parsed or no file part has that field.
// Memory: Form_File.data points into the request body until the request ends. See: form_value, Form_File
form_file :: proc(c: ^Ctx($S), name: string) -> (Form_File, bool) {
	s := form_state(c)
	if s == nil || s.status != 0 {
		return {}, false
	}
	for entry in s.files {
		if entry.field == name {
			return entry.file, true
		}
	}
	return {}, false
}
