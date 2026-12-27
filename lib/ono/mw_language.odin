package ono

import "core:strings"
import i18n "onaz:i18n"

@(private)
DEFAULT_LANGUAGE_NAME :: "lang"

// Language_Source is one place where the middleware looks for a language.
Language_Source :: enum u8 {
	Path,
	Query,
	Cookie,
	Header,
}

// Language_Config configures the language middleware. supported lists the language tags in
// order; the first one is the fallback. The default source order is Query, Cookie, Header.
// A tag from path or query is kept in the cookie when remember is true. Empty, duplicate or
// invalid supported tags are an app_error.
Language_Config :: struct {
	supported:   []string, // "en", "pt-BR", … the first one is the fallback
	from:        []Language_Source, // .Path, .Query, .Cookie, .Header; default: Query, Cookie, Header
	path_param:  string, // Route parameter name for .Path; "lang" when empty
	query_name:  string, // Query key for .Query; "lang" when empty
	cookie_name: string, // Cookie name for .Cookie and remember; "lang" when empty
	remember:    bool, // Keep a language from path or query in the cookie
	skip:        Skip,
}

// Language_Data is the prepared state of the language middleware.
@(private)
Language_Data :: struct {
	skip:        Skip,
	set:         i18n.Language_Set,
	supported:   []string,
	from:        []Language_Source,
	path_param:  string,
	query_name:  string,
	cookie_name: string,
	remember:    bool,
	content:     []Static_Header,
	vary:        Static_Header,
}

// Language_Pick is the result of looking through the configured sources for one request.
@(private)
Language_Pick :: struct {
	index:       int,
	remember:    bool,
	header_seen: bool,
}

// language_prepare checks the settings, prepares the supported tag set and builds the headers.
@(private)
language_prepare :: proc(cfg: Language_Config, env: ^Prepare_Env) -> Prepared {
	d, p := prepared_new(env, Language_Data)
	if d == nil {
		return p
	}
	if problem := language_copy(d, cfg, env); len(problem) > 0 {
		return Prepared{problem = problem}
	}
	if err := i18n.language_set_init(&d.set, d.supported, env.allocator); err != .None {
		return Prepared{problem = language_error_text(err)}
	}
	if problem := language_headers(d, env); len(problem) > 0 {
		return Prepared{problem = problem}
	}
	d.skip = cfg.skip
	return Prepared{data = d}
}

// language_error_text turns a supported-set error into a short message.
@(private)
language_error_text :: proc(err: i18n.Language_Set_Error) -> string {
	switch err {
	case .None:
		return ""
	case .Empty:
		return "supported must have at least one language"
	case .Duplicate:
		return "supported has a duplicate language"
	case .Invalid_Tag:
		return "a supported language tag is not valid"
	case .Invalid_Set:
		return "supported is not usable"
	case .Out_Of_Memory:
		return "out of memory"
	}
	return "supported is not usable"
}

// language_copy copies the supported tags, source order and names into the prepare arena.
@(private)
language_copy :: proc(d: ^Language_Data, cfg: Language_Config, env: ^Prepare_Env) -> string {
	supported, serr := make([]string, len(cfg.supported), env.allocator)
	if serr != nil {
		return "out of memory"
	}
	for tag, i in cfg.supported {
		copy, cerr := strings.clone(tag, env.allocator)
		if cerr != nil {
			return "out of memory"
		}
		supported[i] = copy
	}
	d.supported = supported
	source_count := len(cfg.from) if len(cfg.from) > 0 else 3
	from, ferr := make([]Language_Source, source_count, env.allocator)
	if ferr != nil {
		return "out of memory"
	}
	if len(cfg.from) == 0 {
		from[0], from[1], from[2] = .Query, .Cookie, .Header
	} else {
		for source, i in cfg.from {
			if !language_source_ok(source) {
				return "from has an unknown language source"
			}
			from[i] = source
		}
	}
	d.from = from
	path_param := cfg.path_param if len(cfg.path_param) > 0 else DEFAULT_LANGUAGE_NAME
	query_name := cfg.query_name if len(cfg.query_name) > 0 else DEFAULT_LANGUAGE_NAME
	cookie_name := cfg.cookie_name if len(cfg.cookie_name) > 0 else DEFAULT_LANGUAGE_NAME
	for ch in transmute([]u8)cookie_name {
		if !header_token_char(ch) {
			return "cookie_name is not a valid cookie name"
		}
	}
	problem := ""
	if d.path_param, problem = language_clone_name(path_param, env); len(problem) > 0 {
		return problem
	}
	if d.query_name, problem = language_clone_name(query_name, env); len(problem) > 0 {
		return problem
	}
	if d.cookie_name, problem = language_clone_name(cookie_name, env); len(problem) > 0 {
		return problem
	}
	d.remember = cfg.remember
	return ""
}

// language_source_ok tells if a source is one of the four places the middleware knows.
@(private)
language_source_ok :: proc(source: Language_Source) -> bool {
	return source == .Path || source == .Query || source == .Cookie || source == .Header
}

// language_clone_name copies one configured name into the prepare arena.
@(private)
language_clone_name :: proc(text: string, env: ^Prepare_Env) -> (string, string) {
	copy, err := strings.clone(text, env.allocator)
	if err != nil {
		return "", "out of memory"
	}
	return copy, ""
}

// language_headers builds the Content-Language header of every supported tag and Vary.
@(private)
language_headers :: proc(d: ^Language_Data, env: ^Prepare_Env) -> string {
	headers, herr := make([]Static_Header, len(d.supported), env.allocator)
	if herr != nil {
		return "out of memory"
	}
	for tag, i in d.supported {
		ok: bool
		headers[i], ok = static_header("Content-Language", tag, env.allocator)
		if !ok {
			return "out of memory"
		}
	}
	d.content = headers
	ok: bool
	if d.vary, ok = static_header("Vary", "Accept-Language", env.allocator); !ok {
		return "out of memory"
	}
	return ""
}

// language_run picks the language, sets Content-Language and Vary, remembers path or query picks
// in the cookie, and hands the selection to the handler through the request.
@(private)
language_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	d := (^Language_Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	pick := language_pick(d, c)
	c._language = d
	c._language_index = pick.index
	_ = header_static(c, d.content[pick.index])
	if pick.header_seen {
		if has_resp_header(c, "Vary") {
			add_vary(c, "Accept-Language")
		} else {
			_ = header_static(c, d.vary)
		}
	}
	if d.remember && pick.remember {
		_ = set_cookie(c, Cookie{name = d.cookie_name, value = d.supported[pick.index], path = "/"})
	}
	return next(c)
}

// language_pick walks the configured sources in order and falls back to index 0.
@(private)
language_pick :: proc(d: ^Language_Data, r: ^Request) -> Language_Pick {
	header_seen := false
	for source in d.from {
		switch source {
		case .Path:
			if tag, ok := language_param_value(r, d.path_param); ok {
				if idx, found := i18n.language_find(&d.set, tag); found {
					return Language_Pick{index = idx, remember = true, header_seen = header_seen}
				}
			}
		case .Query:
			if tag, ok := language_query_value(r, d.query_name); ok {
				if idx, found := i18n.language_find(&d.set, tag); found {
					return Language_Pick{index = idx, remember = true, header_seen = header_seen}
				}
			}
		case .Cookie:
			tag := cookie(r, d.cookie_name)
			if len(tag) > 0 {
				if idx, found := i18n.language_find(&d.set, tag); found {
					return Language_Pick{index = idx, header_seen = header_seen}
				}
			}
		case .Header:
			header_seen = true
			accept := req_header(r, "Accept-Language")
			if len(accept) > 0 {
				if idx, matched := i18n.language_negotiate(&d.set, accept); matched {
					return Language_Pick{index = idx, header_seen = true}
				}
			}
		}
	}
	return Language_Pick{index = 0, header_seen = header_seen}
}

// language_param_value reads and decodes one route parameter of the request.
@(private)
language_param_value :: proc(r: ^Request, name: string) -> (string, bool) {
	if r == nil {
		return "", false
	}
	limit := min(r.param_count, MAX_PARAMS)
	for i in 0 ..< limit {
		if r.params[i].key == name {
			return url_decode(r, r.params[i].value, false)
		}
	}
	return "", false
}

// language_query_value reads and decodes one query value of the request.
@(private)
language_query_value :: proc(r: ^Request, name: string) -> (string, bool) {
	if r == nil {
		return "", false
	}
	q := r.query
	i := 0
	for i <= len(q) {
		j := i
		for j < len(q) && q[j] != '&' {
			j += 1
		}
		pair := q[i:j]
		if len(pair) > 0 {
			eq := -1
			for k in 0 ..< len(pair) {
				if pair[k] == '=' {
					eq = k
					break
				}
			}
			key, value := pair, ""
			if eq >= 0 {
				key, value = pair[:eq], pair[eq + 1:]
			}
			if key == name {
				return url_decode(r, value, true)
			}
		}
		if j >= len(q) {
			break
		}
		i = j + 1
	}
	return "", false
}

// language returns the selected language of the request, or "" when the middleware did not run.
language :: proc(r: ^Request) -> string {
	if r == nil || r._language == nil {
		return ""
	}
	idx := r._language_index
	if idx < 0 || idx >= len(r._language.supported) {
		return ""
	}
	return r._language.supported[idx]
}

// language_index returns the selected place in supported, or 0 when the middleware did not run.
language_index :: proc(r: ^Request) -> int {
	if r == nil || r._language == nil {
		return 0
	}
	idx := r._language_index
	if idx < 0 || idx >= len(r._language.supported) {
		return 0
	}
	return idx
}
