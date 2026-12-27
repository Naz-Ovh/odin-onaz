package ono

import se "onaz:valo/schema_export"

// scheme_name_ok tells whether a security name is valid as a key of components: letters, digits, `.`, `-` and `_`.
@(private)
scheme_name_ok :: proc(name: string) -> bool {
	if len(name) == 0 {
		return false
	}
	for c in transmute([]u8)name {
		switch {
		case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9', c == '.', c == '-', c == '_':
		case:
			return false
		}
	}
	return true
}

// scheme_write writes the security scheme object of one Security_Doc.
@(private)
scheme_write :: proc(s: ^se.State, sec: Security_Doc) {
	first := true
	se.put_byte(s, '{')
	switch sec.kind {
	case .Bearer:
		se.put_key(s, &first, "type")
		se.put(s, `"http"`)
		se.put_key(s, &first, "scheme")
		se.put(s, `"bearer"`)
		if len(sec.bearer_format) > 0 {
			se.put_key(s, &first, "bearerFormat")
			se.put_json_string(s, sec.bearer_format)
		}
	case .Basic:
		se.put_key(s, &first, "type")
		se.put(s, `"http"`)
		se.put_key(s, &first, "scheme")
		se.put(s, `"basic"`)
	case .Api_Key, .Cookie:
		place := "header"
		key := "X-API-Key"
		if sec.kind == .Cookie {
			place = "cookie"
			key = "session"
		} else if sec.in_query {
			place = "query"
		}
		if len(sec.key_name) > 0 {
			key = sec.key_name
		}
		se.put_key(s, &first, "type")
		se.put(s, `"apiKey"`)
		se.put_key(s, &first, "in")
		se.put_json_string(s, place)
		se.put_key(s, &first, "name")
		se.put_json_string(s, key)
	}
	if len(sec.description) > 0 {
		se.put_key(s, &first, "description")
		se.put_json_string(s, sec.description)
	}
	se.put_byte(s, '}')
}

// head_render writes the info object, the servers and the security schemes of info into h.
// It returns "" or the reason the info was refused.
@(private)
head_render :: proc(h: ^Doc_Head, info: Openapi_Info) -> string {
	tmp: [dynamic]u8
	tmp.allocator = h.blob.allocator
	defer delete(tmp)
	s := se.state_init(&tmp, {}, nil)
	defer se.state_destroy(&s)
	first := true
	se.put_byte(&s, '{')
	se.put_key(&s, &first, "title")
	se.put_json_string(&s, info.title if len(info.title) > 0 else "API")
	se.put_key(&s, &first, "version")
	se.put_json_string(&s, info.version if len(info.version) > 0 else "0.0.0")
	if len(info.description) > 0 {
		se.put_key(&s, &first, "description")
		se.put_json_string(&s, info.description)
	}
	se.put_byte(&s, '}')
	ok: bool
	if h.info, ok = blob_put(&h.blob, string(tmp[:])); !ok || s.err != .None {
		return "out of memory"
	}
	clear(&tmp)
	if len(info.servers) > 0 {
		se.put_byte(&s, '[')
		for url, i in info.servers {
			if i > 0 {
				se.put_byte(&s, ',')
			}
			se.put(&s, `{"url":`)
			se.put_json_string(&s, url)
			se.put_byte(&s, '}')
		}
		se.put_byte(&s, ']')
	}
	if h.servers, ok = blob_put(&h.blob, string(tmp[:])); !ok || s.err != .None {
		return "out of memory"
	}
	clear(&tmp)
	if len(info.security) > 0 {
		se.put_byte(&s, '{')
		for sec, i in info.security {
			if !scheme_name_ok(sec.name) {
				return "a security name may only have letters, digits, dot, dash and underscore"
			}
			for other in info.security[:i] {
				if other.name == sec.name {
					return "a security name is used twice"
				}
			}
			if i > 0 {
				se.put_byte(&s, ',')
			}
			se.put_json_string(&s, sec.name)
			se.put_byte(&s, ':')
			scheme_write(&s, sec)
			name, nok := blob_put(&h.blob, sec.name)
			if !nok {
				return "out of memory"
			}
			if _, err := append(&h.names, name); err != nil {
				return "out of memory"
			}
		}
		se.put_byte(&s, '}')
	}
	if h.schemes, ok = blob_put(&h.blob, string(tmp[:])); !ok || s.err != .None {
		return "out of memory"
	}
	h.include_undescribed = info.include_undescribed
	return ""
}
