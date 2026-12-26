// HTTP client, auth header injection, endpoints and raw escape hatch for
// onaz:sdk/gemini. API keys travel only in the x-goog-api-key header.
package gemini

import "base:runtime"
import "core:strconv"
import "core:strings"
import "onaz:encoding/njson"
import "onaz:net/http"

@(private)
map_http_error :: proc (err: http.Error) -> Error {
	if err == nil { return .None }
	#partial switch e in err {
	case runtime.Allocator_Error:
		return .Out_Of_Memory
	case:
		return .Http_Error
	}
}

@(private, require_results)
client_pool :: proc (client: ^Client) -> ^http.Pool {
	if client == nil || client.config.no_connection_reuse { return nil }
	if client.owns_pool { return &client.pool }
	return client.config.http_options.pool
}

// client_close_idle closes every idle pooled connection and returns how many.
client_close_idle :: proc (client: ^Client) -> int {
	return http.pool_close_idle(client_pool(client))
}

@(require_results)
client_init :: proc (
	client: ^Client,
	config: Config,
	allocator := context.allocator,
) -> Error {
	if client == nil || len(config.api_key) == 0 { return .Invalid_Argument }
	alloc := allocator
	if alloc.procedure == nil { alloc = context.allocator }
	client^ = {}
	key_bytes, kerr := make([]u8, len(config.api_key), alloc)
	if kerr != nil { return .Out_Of_Memory }
	copy(key_bytes, config.api_key)
	base := config.base_url
	if len(base) == 0 { base = DEFAULT_BASE_URL }
	for len(base) > 1 && base[len(base) - 1] == '/' { base = base[:len(base) - 1] }
	base_bytes, berr := make([]u8, len(base), alloc)
	if berr != nil {
		runtime.delete(key_bytes, alloc)
		return .Out_Of_Memory
	}
	copy(base_bytes, base)
	client.config = config
	client.config.api_key = string(key_bytes)
	client.config.base_url = string(base_bytes)
	client.allocator = alloc
	client.owned_key = key_bytes
	client.owned_base = base_bytes
	if !config.no_connection_reuse && config.http_options.pool == nil {
		http.init_pool(&client.pool, {}, alloc)
		client.owns_pool = true
	}
	return .None
}

client_destroy :: proc (client: ^Client) {
	if client == nil { return }
	allocator := client.allocator
	if client.owns_pool { http.pool_close(&client.pool) }
	if client.owned_key != nil { runtime.delete(client.owned_key, allocator) }
	if client.owned_base != nil { runtime.delete(client.owned_base, allocator) }
	client^ = {}
}

@(private)
append_text :: proc (buf: ^[dynamic]u8, text: string) -> bool {
	if len(text) == 0 { return true }
	if _, aerr := append(buf, ..transmute([]u8)text); aerr != nil { return false }
	return true
}

@(private, require_results)
build_url :: proc (
	c: ^Client,
	path, query: string,
	allocator: runtime.Allocator,
) -> (
	[]u8,
	Error,
) {
	buf: [dynamic]u8
	buf.allocator = allocator
	if !append_text(&buf, c.config.base_url) { delete(buf); return nil, .Out_Of_Memory }
	if len(path) == 0 || path[0] != '/' {
		if _, aerr := append(&buf, u8('/')); aerr != nil { delete(buf); return nil, .Out_Of_Memory }
	}
	if !append_text(&buf, path) { delete(buf); return nil, .Out_Of_Memory }
	if len(query) > 0 {
		sep := u8('?')
		if strings.index_byte(path, '?') >= 0 { sep = '&' }
		if _, aerr := append(&buf, sep); aerr != nil { delete(buf); return nil, .Out_Of_Memory }
		if !append_text(&buf, query) { delete(buf); return nil, .Out_Of_Memory }
	}
	return buf[:], .None
}

@(private)
append_header :: proc (
	dst: ^[dynamic]http.Header,
	name, value: string,
	skip_existing: bool,
) -> Error {
	if skip_existing {
		for h in dst^ {
			if http.eq_ignore_case(h.name, name) { return .None }
		}
	}
	if _, aerr := append(dst, http.Header{name = name, value = value}); aerr != nil {
		return .Out_Of_Memory
	}
	return .None
}

@(private)
append_header_list :: proc (dst: ^[dynamic]http.Header, list: []http.Header) -> Error {
	for h in list {
		if http.eq_ignore_case(h.name, "x-goog-api-key") { continue }
		if err := append_header(dst, h.name, h.value, true); err != .None { return err }
	}
	return .None
}

@(private, require_results)
build_headers :: proc (
	c: ^Client,
	extra: []http.Header,
	content_type: string,
	allocator: runtime.Allocator,
) -> (
	[]http.Header,
	Error,
) {
	headers: [dynamic]http.Header
	headers.allocator = allocator
	if err := append_header(&headers, "x-goog-api-key", c.config.api_key, false); err != .None {
		delete(headers)
		return nil, err
	}
	if err := append_header_list(&headers, c.config.extra_headers); err != .None { delete(headers); return nil, err }
	if err := append_header_list(&headers, c.config.http_options.headers); err != .None { delete(headers); return nil, err }
	if err := append_header_list(&headers, extra); err != .None { delete(headers); return nil, err }
	if len(content_type) > 0 && !http.has_header(headers[:], "Content-Type") {
		if err := append_header(&headers, "Content-Type", content_type, false); err != .None { delete(headers); return nil, err }
	}
	out, ferr := finish_array(&headers, allocator)
	if ferr != .None { delete(headers); return nil, ferr }
	return out, .None
}

@(private, require_results)
build_model_path :: proc (
	model, method: string,
	allocator: runtime.Allocator,
) -> (
	[]u8,
	Error,
) {
	m := model
	if len(m) > 0 && m[0] == '/' { m = m[1:] }
	if strings.has_prefix(m, "models/") { m = m[7:] }
	buf: [dynamic]u8
	buf.allocator = allocator
	if !append_text(&buf, "/models/") { delete(buf); return nil, .Out_Of_Memory }
	if !append_text(&buf, m) { delete(buf); return nil, .Out_Of_Memory }
	if _, aerr := append(&buf, u8(':')); aerr != nil { delete(buf); return nil, .Out_Of_Memory }
	if !append_text(&buf, method) { delete(buf); return nil, .Out_Of_Memory }
	return buf[:], .None
}

@(private, require_results)
copy_response_headers :: proc (
	headers: []http.Header,
	allocator: runtime.Allocator,
) -> (
	out: []http.Header,
	storage: []u8,
	err: Error,
) {
	if len(headers) == 0 { return nil, nil, .None }
	total := 0
	for h in headers { total += len(h.name) + len(h.value) }
	arr, aerr := make([]http.Header, len(headers), allocator)
	if aerr != nil { return nil, nil, .Out_Of_Memory }
	if total > 0 {
		buf, serr := make([]u8, total, allocator)
		if serr != nil {
			runtime.delete(arr, allocator)
			return nil, nil, .Out_Of_Memory
		}
		storage = buf
	}
	pos := 0
	for h, i in headers {
		nlen := len(h.name)
		if nlen > 0 { copy(storage[pos:pos + nlen], h.name) }
		vpos := pos + nlen
		vlen := len(h.value)
		if vlen > 0 { copy(storage[vpos:vpos + vlen], h.value) }
		arr[i] = http.Header{
			name  = string(storage[pos:vpos]),
			value = string(storage[vpos:vpos + vlen]),
		}
		pos = vpos + vlen
	}
	return arr, storage, .None
}

@(private)
fill_api_error :: proc (
	res: ^http.Result,
	status: u16,
	error_info: ^Api_Error_Info,
	allocator: runtime.Allocator,
) -> Error {
	err_body, berr := http.body_read_all(res, allocator)
	if berr != nil {
		if error_info != nil {
			error_info^ = Api_Error_Info{http_status = status, allocator = allocator}
		}
		return .Api_Error
	}
	info := parse_api_error(err_body, status, allocator)
	if err_body != nil { runtime.delete(err_body, allocator) }
	if error_info != nil {
		error_info^ = info
	} else {
		api_error_destroy(&info)
	}
	return .Api_Error
}

// do_request performs one raw authenticated request against base_url + path.
// path is joined to the base URL (with query appended when non-empty), the
// x-goog-api-key header is injected, and non-2xx responses become Api_Error.
@(require_results)
do_request :: proc (
	c: ^Client,
	method: http.Method,
	path: string,
	query: string = "",
	body: []u8 = nil,
	extra_headers: []http.Header = nil,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	Raw_Response,
	Error,
) {
	if c == nil || len(c.config.api_key) == 0 { return {}, .Invalid_Argument }
	alloc := allocator
	if alloc.procedure == nil { alloc = context.allocator }
	url_bytes, uerr := build_url(c, path, query, alloc)
	if uerr != .None { return {}, uerr }
	defer runtime.delete(url_bytes, alloc)
	content_type := "application/json" if body != nil else ""
	headers, herr := build_headers(c, extra_headers, content_type, alloc)
	if herr != .None { return {}, herr }
	defer runtime.delete(headers, alloc)
	opts := c.config.http_options
	opts.pool = client_pool(c)
	opts.headers = headers
	http_res, http_err := http.request(method, string(url_bytes), body, opts, alloc)
	defer http.result_destroy(&http_res)
	if http_err != nil { return {}, map_http_error(http_err) }
	status := http_res.status
	if status < 200 || status > 299 {
		return {}, fill_api_error(&http_res, status, error_info, alloc)
	}
	body_bytes, berr := http.body_read_all(&http_res, alloc)
	if berr != nil { return {}, map_http_error(berr) }
	copied, storage, cerr := copy_response_headers(http_res.headers, alloc)
	if cerr != .None {
		if body_bytes != nil { runtime.delete(body_bytes, alloc) }
		return {}, cerr
	}
	return Raw_Response{
		status         = status,
		headers        = copied,
		body           = body_bytes,
		allocator      = alloc,
		header_storage = storage,
	}, .None
}

@(require_results)
generate_content :: proc (
	c: ^Client,
	model: string,
	req: Generate_Request,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	Generate_Response,
	Error,
) {
	if c == nil || len(model) == 0 { return {}, .Invalid_Argument }
	alloc := allocator
	if alloc.procedure == nil { alloc = context.allocator }
	body, eerr := encode_generate_request(req, alloc)
	if eerr != .None { return {}, eerr }
	defer runtime.delete(body, alloc)
	path, perr := build_model_path(model, "generateContent", alloc)
	if perr != .None { return {}, perr }
	defer runtime.delete(path, alloc)
	raw, rerr := do_request(c, .POST, string(path), "", body, nil, error_info, alloc)
	if rerr != .None { return {}, rerr }
	defer raw_response_destroy(&raw)
	return parse_generate_response(raw.body, alloc)
}

@(require_results)
embed_content :: proc (
	c: ^Client,
	model: string,
	req: Embed_Request,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	Embed_Response,
	Error,
) {
	if c == nil || len(model) == 0 { return {}, .Invalid_Argument }
	alloc := allocator
	if alloc.procedure == nil { alloc = context.allocator }
	body, eerr := encode_embed_request(req, model, alloc)
	if eerr != .None { return {}, eerr }
	defer runtime.delete(body, alloc)
	path, perr := build_model_path(model, "embedContent", alloc)
	if perr != .None { return {}, perr }
	defer runtime.delete(path, alloc)
	raw, rerr := do_request(c, .POST, string(path), "", body, nil, error_info, alloc)
	if rerr != .None { return {}, rerr }
	defer raw_response_destroy(&raw)
	return parse_embed_response(raw.body, alloc)
}

@(private)
append_url_encoded :: proc (buf: ^[dynamic]u8, text: string) -> bool {
	hex := "0123456789ABCDEF"
	for i in 0 ..< len(text) {
		b := text[i]
		plain := (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') ||
			(b >= '0' && b <= '9') || b == '-' || b == '_' || b == '.' || b == '~'
		if plain {
			if _, aerr := append(buf, b); aerr != nil { return false }
			continue
		}
		if _, aerr := append(buf, u8('%')); aerr != nil { return false }
		if _, aerr := append(buf, hex[b >> 4]); aerr != nil { return false }
		if _, aerr := append(buf, hex[b & 15]); aerr != nil { return false }
	}
	return true
}

@(private, require_results)
parse_model :: proc (c: ^njson.Cursor, allocator: runtime.Allocator) -> (Model, Error) {
	model: Model
	if err := njson.cursor_enter_object(c); err.code != .None { return {}, map_njson_error(err) }
	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None { model_destroy(&model, allocator); return {}, map_njson_error(ferr) }
		if !has_more { break }
		switch key {
		case "name", "displayName", "description", "version":
			s, serr := read_owned_string(c, allocator)
			if serr != .None { model_destroy(&model, allocator); return {}, serr }
			switch key {
			case "name": free_owned_string(model.name, allocator); model.name = s
			case "displayName": free_owned_string(model.display_name, allocator); model.display_name = s
			case "description": free_owned_string(model.description, allocator); model.description = s
			case "version": free_owned_string(model.version, allocator); model.version = s
			}
		case "inputTokenLimit", "outputTokenLimit":
			v, verr := read_maybe_int(c)
			if verr != .None { model_destroy(&model, allocator); return {}, verr }
			if n, ok := v.?; ok {
				if key == "inputTokenLimit" { model.input_token_limit = n } else { model.output_token_limit = n }
			}
		case "supportedGenerationMethods":
			kind, kerr := njson.cursor_peek_kind(c)
			if kerr.code != .None { model_destroy(&model, allocator); return {}, map_njson_error(kerr) }
			if kind == .Null {
				_ = njson.cursor_read_null(c)
				continue
			}
			if aerr := njson.cursor_enter_array(c); aerr.code != .None { model_destroy(&model, allocator); return {}, map_njson_error(aerr) }
			methods: [dynamic]string
			methods.allocator = allocator
			afirst := true
			for {
				more, merr := njson.cursor_next_elem(c, &afirst)
				if merr.code != .None { for m in methods { free_owned_string(m, allocator) }; delete(methods); model_destroy(&model, allocator); return {}, map_njson_error(merr) }
				if !more { break }
				m, serr := read_owned_string(c, allocator)
				if serr != .None { for x in methods { free_owned_string(x, allocator) }; delete(methods); model_destroy(&model, allocator); return {}, serr }
				if _, ap := append(&methods, m); ap != nil {
					free_owned_string(m, allocator)
					for x in methods { free_owned_string(x, allocator) }
					delete(methods)
					model_destroy(&model, allocator)
					return {}, .Out_Of_Memory
				}
			}
			for x in model.supported_generation_methods { free_owned_string(x, allocator) }
			if model.supported_generation_methods != nil { runtime.delete(model.supported_generation_methods, allocator) }
			sliced, ferr2 := finish_array(&methods, allocator)
			if ferr2 != .None {
				for x in methods { free_owned_string(x, allocator) }
				delete(methods)
				model_destroy(&model, allocator)
				return {}, ferr2
			}
			model.supported_generation_methods = sliced
		case:
			serr := njson.cursor_skip(c)
			if serr.code != .None { model_destroy(&model, allocator); return {}, map_njson_error(serr) }
		}
	}
	return model, .None
}

@(private, require_results)
parse_models_response :: proc (
	body: []u8,
	allocator: runtime.Allocator,
) -> (
	resp: List_Models_Response,
	err: Error,
) {
	resp.allocator = allocator
	c := njson.cursor_init(body)
	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)
	if oerr := njson.cursor_enter_object(&c); oerr.code != .None { return {}, map_njson_error(oerr) }
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, &scratch)
		if ferr.code != .None { list_models_response_destroy(&resp); return {}, map_njson_error(ferr) }
		if !has_more { break }
		switch key {
		case "models":
			if aerr := njson.cursor_enter_array(&c); aerr.code != .None { list_models_response_destroy(&resp); return {}, map_njson_error(aerr) }
			models: [dynamic]Model
			models.allocator = allocator
			afirst := true
			for {
				more, merr := njson.cursor_next_elem(&c, &afirst)
				if merr.code != .None { for i in 0 ..< len(models) { model_destroy(&models[i], allocator) }; delete(models); list_models_response_destroy(&resp); return {}, map_njson_error(merr) }
				if !more { break }
				model, perr := parse_model(&c, allocator)
				if perr != .None { for i in 0 ..< len(models) { model_destroy(&models[i], allocator) }; delete(models); list_models_response_destroy(&resp); return {}, perr }
				if _, ap := append(&models, model); ap != nil {
					model_destroy(&model, allocator)
					for i in 0 ..< len(models) { model_destroy(&models[i], allocator) }
					delete(models)
					list_models_response_destroy(&resp)
					return {}, .Out_Of_Memory
				}
			}
			sliced, ferr2 := finish_array(&models, allocator)
			if ferr2 != .None {
				for i in 0 ..< len(models) { model_destroy(&models[i], allocator) }
				delete(models)
				list_models_response_destroy(&resp)
				return {}, ferr2
			}
			list_models_response_destroy(&resp)
			resp.models = sliced
		case "nextPageToken":
			s, serr := read_owned_string(&c, allocator)
			if serr != .None { list_models_response_destroy(&resp); return {}, serr }
			free_owned_string(resp.next_page_token, allocator)
			resp.next_page_token = s
		case:
			serr := njson.cursor_skip(&c)
			if serr.code != .None { list_models_response_destroy(&resp); return {}, map_njson_error(serr) }
		}
	}
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
		list_models_response_destroy(&resp)
		return {}, map_njson_error(terr)
	}
	return resp, .None
}

// list_models lists available models, optionally paged by page_size and
// page_token. Release the result with list_models_response_destroy.
@(require_results)
list_models :: proc (
	c: ^Client,
	page_size := 0,
	page_token := "",
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	List_Models_Response,
	Error,
) {
	if c == nil { return {}, .Invalid_Argument }
	alloc := allocator
	if alloc.procedure == nil { alloc = context.allocator }
	query: [dynamic]u8
	query.allocator = alloc
	defer delete(query)
	if page_size > 0 {
		if !append_text(&query, "pageSize=") { return {}, .Out_Of_Memory }
		tmp: [32]u8
		text, ok := strconv.write_int(tmp[:], i64(page_size), 10)
		if !ok { return {}, .Invalid_Argument }
		if !append_text(&query, text) { return {}, .Out_Of_Memory }
	}
	if len(page_token) > 0 {
		if len(query) > 0 {
			if _, aerr := append(&query, u8('&')); aerr != nil { return {}, .Out_Of_Memory }
		}
		if !append_text(&query, "pageToken=") { return {}, .Out_Of_Memory }
		if !append_url_encoded(&query, page_token) { return {}, .Out_Of_Memory }
	}
	raw, rerr := do_request(c, .GET, "/models", string(query[:]), nil, nil, error_info, alloc)
	if rerr != .None { return {}, rerr }
	defer raw_response_destroy(&raw)
	return parse_models_response(raw.body, alloc)
}
