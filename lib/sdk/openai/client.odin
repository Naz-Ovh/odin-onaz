// Thin OpenAI-compatible HTTP client, request headers, raw escape hatch and typed endpoints.
package openai
import "base:runtime"
import "core:strings"
import "onaz:encoding/njson"
import "onaz:net/http"
import "onaz:net/http/multipart"
// resolve_allocator returns the caller allocator or context.allocator for zero values.
resolve_allocator :: proc (allocator: runtime.Allocator) -> runtime.Allocator {
	if allocator.procedure == nil { return context.allocator }
	return allocator
}
@(private, require_results) client_pool :: proc(client: ^Client) -> ^http.Pool {
	if client == nil || client.config.no_connection_reuse { return nil }
	if client.owns_pool { return &client.pool }
	return client.config.http_options.pool
}
// client_close_idle closes every idle pooled connection and returns how many.
client_close_idle :: proc (c: ^Client) -> int {
	return http.pool_close_idle(client_pool(c))
}
@(private) clone_opt_string :: proc (text: string, allocator: runtime.Allocator) -> (string, Error) {
	if len(text) == 0 { return "", .None }
	cloned, cerr := strings.clone(text, allocator)
	if cerr != nil { return "", .Out_Of_Memory }
	return cloned, .None
}
@(private) destroy_owned_headers :: proc (headers: []http.Header, allocator: runtime.Allocator) {
	for h in headers {
		free_string(h.name, allocator)
		free_string(h.value, allocator)
	}
	if raw_data(headers) != nil { runtime.delete(headers, allocator) }
}
@(private) clone_headers :: proc (src: []http.Header, allocator: runtime.Allocator) -> (dst: []http.Header, err: Error) {
	if len(src) == 0 { return nil, .None }
	headers, merr := make([]http.Header, len(src), allocator)
	if merr != nil { return nil, .Out_Of_Memory }
	for i in 0 ..< len(src) {
		name, nerr := clone_opt_string(src[i].name, allocator)
		if nerr != .None {
			destroy_owned_headers(headers[:i], allocator)
			return nil, nerr
		}
		headers[i].name = name
		value, verr := clone_opt_string(src[i].value, allocator)
		if verr != .None {
			free_string(name, allocator)
			destroy_owned_headers(headers[:i], allocator)
			return nil, verr
		}
		headers[i].value = value
	}
	return headers, .None
}
// client_init clones cfg strings and headers so the client owns its configuration.
@(require_results) client_init :: proc (c: ^Client, cfg: Config, allocator := context.allocator) -> Error {
	if c == nil { return .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	c^ = Client{allocator = alloc}
	base := cfg.base_url
	if len(base) == 0 { base = DEFAULT_BASE_URL }
	for len(base) > 0 && base[len(base) - 1] == '/' { base = base[:len(base) - 1] }
	api_key, aerr := clone_opt_string(cfg.api_key, alloc)
	if aerr != .None { client_destroy(c); return aerr }
	c.config.api_key = api_key
	base_url, berr := clone_opt_string(base, alloc)
	if berr != .None { client_destroy(c); return berr }
	c.config.base_url = base_url
	org, oerr := clone_opt_string(cfg.organization, alloc)
	if oerr != .None { client_destroy(c); return oerr }
	c.config.organization = org
	project, perr := clone_opt_string(cfg.project, alloc)
	if perr != .None { client_destroy(c); return perr }
	c.config.project = project
	extra, eerr := clone_headers(cfg.extra_headers, alloc)
	if eerr != .None { client_destroy(c); return eerr }
	c.owned_extra = extra
	c.config.extra_headers = extra
	http_headers, herr := clone_headers(cfg.http_options.headers, alloc)
	if herr != .None { client_destroy(c); return herr }
	c.owned_http = http_headers
	c.config.http_options = cfg.http_options
	c.config.http_options.headers = http_headers
	c.config.no_connection_reuse = cfg.no_connection_reuse
	if !cfg.no_connection_reuse && cfg.http_options.pool == nil {
		http.init_pool(&c.pool, {}, alloc)
		c.owns_pool = true
	}
	return .None
}
// client_destroy frees the cloned configuration, closes the pool and resets the client to zero.
client_destroy :: proc (c: ^Client) {
	if c == nil { return }
	alloc := resolve_allocator(c.allocator)
	if c.owns_pool { http.pool_close(&c.pool) }
	free_string(c.config.api_key, alloc)
	free_string(c.config.base_url, alloc)
	free_string(c.config.organization, alloc)
	free_string(c.config.project, alloc)
	destroy_owned_headers(c.owned_extra, alloc)
	destroy_owned_headers(c.owned_http, alloc)
	c^ = Client{}
}
@(private) Headers_Bundle :: struct {
	headers:   []http.Header,
	auth_buf:  []u8,
	allocator: runtime.Allocator,
}
@(private) destroy_headers_bundle :: proc (bundle: ^Headers_Bundle) {
	if bundle == nil { return }
	if raw_data(bundle.headers) != nil { runtime.delete(bundle.headers, bundle.allocator) }
	free_bytes(bundle.auth_buf, bundle.allocator)
	bundle^ = {}
}
@(private) config_has_header :: proc (cfg: ^Config, name: string) -> bool {
	for h in cfg.extra_headers {
		if http.eq_ignore_case(h.name, name) { return true }
	}
	for h in cfg.http_options.headers {
		if http.eq_ignore_case(h.name, name) { return true }
	}
	return false
}
@(private) build_headers :: proc (cfg: ^Config, content_type: string, bodyful: bool, allocator: runtime.Allocator) -> (bundle: Headers_Bundle, err: Error) {
	alloc := resolve_allocator(allocator)
	user_count := len(cfg.extra_headers) + len(cfg.http_options.headers)
	need_auth := len(cfg.api_key) > 0 && !config_has_header(cfg, "Authorization")
	need_org := len(cfg.organization) > 0 && !config_has_header(cfg, "OpenAI-Organization")
	need_project := len(cfg.project) > 0 && !config_has_header(cfg, "OpenAI-Project")
	need_ct := bodyful && len(content_type) > 0 && !config_has_header(cfg, "Content-Type")
	extra_count := 0
	if need_auth { extra_count += 1 }
	if need_org { extra_count += 1 }
	if need_project { extra_count += 1 }
	if need_ct { extra_count += 1 }
	if user_count > max(int) - extra_count { return {}, .Invalid_Argument }
	total := user_count + extra_count
	if total == 0 {
		bundle.allocator = alloc
		return bundle, .None
	}
	headers, merr := make([]http.Header, total, alloc)
	if merr != nil { return {}, .Out_Of_Memory }
	bundle = Headers_Bundle{headers = headers, allocator = alloc}
	at := 0
	for h in cfg.extra_headers { headers[at] = h; at += 1 }
	for h in cfg.http_options.headers { headers[at] = h; at += 1 }
	if need_auth {
		if len(cfg.api_key) > max(int) - 7 {
			destroy_headers_bundle(&bundle)
			return {}, .Invalid_Argument
		}
		auth_buf, aerr := make([]u8, 7 + len(cfg.api_key), alloc)
		if aerr != nil {
			destroy_headers_bundle(&bundle)
			return {}, .Out_Of_Memory
		}
		copy(auth_buf[:7], "Bearer ")
		copy(auth_buf[7:], cfg.api_key)
		bundle.auth_buf = auth_buf
		headers[at] = http.Header{name = "Authorization", value = string(auth_buf)}
		at += 1
	}
	if need_org {
		headers[at] = http.Header{name = "OpenAI-Organization", value = cfg.organization}
		at += 1
	}
	if need_project {
		headers[at] = http.Header{name = "OpenAI-Project", value = cfg.project}
		at += 1
	}
	if need_ct {
		headers[at] = http.Header{name = "Content-Type", value = content_type}
	}
	return bundle, .None
}
@(private) build_url :: proc (c: ^Client, path: string, allocator: runtime.Allocator) -> (url: string, err: Error) {
	if c == nil { return "", .Invalid_Argument }
	if strings.has_prefix(path, "http://") || strings.has_prefix(path, "https://") { return clone_opt_string(path, allocator) }
	base := c.config.base_url
	if len(base) == 0 { base = DEFAULT_BASE_URL }
	for len(base) > 0 && base[len(base) - 1] == '/' { base = base[:len(base) - 1] }
	if len(path) == 0 { return clone_opt_string(base, allocator) }
	slash := 0
	if path[0] != '/' { slash = 1 }
	if len(path) > max(int) - slash || len(base) > max(int) - slash - len(path) { return "", .Invalid_Argument }
	total := len(base) + slash + len(path)
	out, merr := make([]u8, total, allocator)
	if merr != nil { return "", .Out_Of_Memory }
	copy(out, base)
	pos := len(base)
	if slash == 1 { out[pos] = '/'; pos += 1 }
	copy(out[pos:], path)
	return string(out), .None
}
@(private) map_http_error :: proc (err: http.Error) -> Error {
	if err == nil { return .None }
	#partial switch e in err {
	case runtime.Allocator_Error: return .Out_Of_Memory
	case: return .Http_Error
	}
	return .Http_Error
}
@(private) map_multipart_error :: proc (e: multipart.Error) -> Error {
	if e == .None { return .None }
	if e == .Out_Of_Memory { return .Out_Of_Memory }
	return .Invalid_Argument
}
@(private) trim_ows :: proc (text: string) -> string {
	start := 0
	end := len(text)
	for start < end && (text[start] == ' ' || text[start] == '\t') { start += 1 }
	for end > start && (text[end - 1] == ' ' || text[end - 1] == '\t') { end -= 1 }
	return text[start:end]
}
@(private) parse_retry_after :: proc (headers: []http.Header) -> i64 {
	for h in headers {
		if !http.eq_ignore_case(h.name, "Retry-After") { continue }
		value := trim_ows(h.value)
		if len(value) == 0 { return 0 }
		total := i64(0)
		for i in 0 ..< len(value) {
			c := value[i]
			if c < '0' || c > '9' { return 0 }
			digit := i64(c - '0')
			if total > (max(i64) - digit) / 10 { return 0 }
			total = total * 10 + digit
		}
		return total
	}
	return 0
}
@(private) clear_api_error_fields :: proc (info: ^Api_Error_Info) {
	alloc := resolve_allocator(info.allocator)
	free_string(info.message, alloc)
	free_string(info.type, alloc)
	free_string(info.param, alloc)
	free_string(info.code, alloc)
	info.message = ""
	info.type = ""
	info.param = ""
	info.code = ""
}
@(private) parse_api_error_object :: proc (dec: ^Dec, info: ^Api_Error_Info) {
	if !dec_enter_object(dec) { return }
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "message":
			replace_owned_string(&info.message, dec_read_string_owned(dec), dec.alloc)
		case "type":
			replace_owned_string(&info.type, dec_read_string_owned(dec), dec.alloc)
		case "param":
			replace_owned_string(&info.param, dec_read_string_owned(dec), dec.alloc)
		case "code":
			replace_owned_string(&info.code, dec_read_string_owned(dec), dec.alloc)
		case:
			dec_skip(dec)
		}
		if dec.err != .None { return }
	}
}
@(private) parse_api_error_fields :: proc (dec: ^Dec, info: ^Api_Error_Info) {
	if !dec_enter_object(dec) { return }
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "error":
			kind := dec_peek(dec)
			if kind == .Object {
				parse_api_error_object(dec, info)
			} else if kind == .String {
				replace_owned_string(&info.message, dec_read_string_owned(dec), dec.alloc)
			} else {
				dec_skip(dec)
			}
		case "message":
			replace_owned_string(&info.message, dec_read_string_owned(dec), dec.alloc)
		case "type":
			replace_owned_string(&info.type, dec_read_string_owned(dec), dec.alloc)
		case "param":
			replace_owned_string(&info.param, dec_read_string_owned(dec), dec.alloc)
		case "code":
			replace_owned_string(&info.code, dec_read_string_owned(dec), dec.alloc)
		case:
			dec_skip(dec)
		}
		if dec.err != .None { return }
	}
}
@(private) parse_api_error :: proc (body: []u8, status: u16, retry_after_sec: i64, allocator: runtime.Allocator) -> (info: Api_Error_Info, err: Error) {
	alloc := resolve_allocator(allocator)
	info = Api_Error_Info{status = status, retry_after_sec = retry_after_sec, allocator = alloc}
	if len(body) == 0 { return info, .None }
	dec: Dec
	dec_init(&dec, body, alloc)
	defer dec_destroy(&dec)
	parse_api_error_fields(&dec, &info)
	if dec.err == .Out_Of_Memory {
		clear_api_error_fields(&info)
		return info, .Out_Of_Memory
	}
	if dec.err != .None {
		clear_api_error_fields(&info)
		return info, .None
	}
	dec_finish(&dec)
	if dec.err != .None {
		clear_api_error_fields(&info)
		return info, .None
	}
	return info, .None
}
// do_request posts any method/path relative to base_url with auth headers and returns the 2xx body.
@(require_results) do_request :: proc (c: ^Client, method: http.Method, path: string, body: []u8, content_type := "application/json", allocator := context.allocator) -> (resp_body: []u8, status: u16, api_err: Api_Error_Info, err: Error) {
	if c == nil { return nil, 0, {}, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	url, uerr := build_url(c, path, alloc)
	if uerr != .None { return nil, 0, {}, uerr }
	defer free_string(url, alloc)
	bodyful := len(body) > 0 || method == .POST || method == .PUT || method == .PATCH || method == .QUERY
	headers, herr := build_headers(&c.config, content_type, bodyful, alloc)
	if herr != .None { return nil, 0, {}, herr }
	defer destroy_headers_bundle(&headers)
	options := c.config.http_options
	options.pool = client_pool(c)
	options.headers = headers.headers
	res, http_err := http.request(method, url, body, options, alloc)
	defer http.result_destroy(&res)
	if http_err != nil { return nil, 0, {}, map_http_error(http_err) }
	status = res.status
	if status < 200 || status >= 300 {
		error_body, read_err := http.body_read_all(&res, alloc)
		if read_err != nil { return nil, status, {}, map_http_error(read_err) }
		defer free_bytes(error_body, alloc)
		retry_after := parse_retry_after(res.headers)
		info, perr := parse_api_error(error_body, status, retry_after, alloc)
		if perr != .None {
			return nil, status, Api_Error_Info{status = status, retry_after_sec = retry_after, allocator = alloc}, perr
		}
		return nil, status, info, .Api_Error
	}
	data, read_err := http.body_read_all(&res, alloc)
	if read_err != nil { return nil, status, {}, map_http_error(read_err) }
	return data, status, {}, .None
}
@(private) deliver_api_error :: proc (dst: ^Api_Error_Info, src: ^Api_Error_Info) {
	if dst == nil {
		api_error_destroy(src)
		return
	}
	dst^ = src^
	src^ = {}
}
// chat_completions performs a synchronous Chat Completions request.
@(require_results) chat_completions :: proc (c: ^Client, req: ^Chat_Request, api_error: ^Api_Error_Info = nil, allocator := context.allocator) -> (resp: Chat_Response, err: Error) {
	alloc := resolve_allocator(allocator)
	body, eerr := encode_chat_request(req, alloc)
	if eerr != .None { return {}, eerr }
	defer free_bytes(body, alloc)
	raw, _, api_err, derr := do_request(c, .POST, "/chat/completions", body, "application/json", alloc)
	if derr != .None {
		deliver_api_error(api_error, &api_err)
		return {}, derr
	}
	defer free_bytes(raw, alloc)
	parsed, perr := parse_chat_response(raw, alloc)
	if perr != .None { return {}, perr }
	return parsed, .None
}
@(private) parse_model_item_value :: proc (dec: ^Dec) -> (item: Model_Info, ok: bool) {
	if !dec_enter_object(dec) { return {}, false }
	success := false
	defer if !success {
		free_string(item.id, dec.alloc)
		free_string(item.object, dec.alloc)
		free_string(item.owned_by, dec.alloc)
	}
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "id": replace_owned_string(&item.id, dec_read_string_owned(dec), dec.alloc)
		case "object": replace_owned_string(&item.object, dec_read_string_owned(dec), dec.alloc)
		case "created": item.created = dec_read_i64(dec)
		case "owned_by": replace_owned_string(&item.owned_by, dec_read_string_owned(dec), dec.alloc)
		case: dec_skip(dec)
		}
		if dec.err != .None { return {}, false }
	}
	success = dec.err == .None
	return item, success
}
@(private) parse_models_response :: proc (body: []u8, allocator: runtime.Allocator) -> (resp: Models_Response, err: Error) {
	dec: Dec
	dec_init(&dec, body, allocator)
	defer dec_destroy(&dec)
	resp.allocator = dec.alloc
	success := false
	defer if !success { models_response_destroy(&resp) }
	if !dec_enter_object(&dec) { return {}, dec.err }
	items: [dynamic]Model_Info
	items.allocator = dec.alloc
	items_ok := false
	defer if !items_ok && raw_data(items) != nil {
		for item in items { free_string(item.id, dec.alloc); free_string(item.object, dec.alloc); free_string(item.owned_by, dec.alloc) }
		runtime.delete(items[:], dec.alloc)
	}
	first := true
	for {
		key, has_more := dec_next_field(&dec, &first)
		if !has_more { break }
		switch key {
		case "object": replace_owned_string(&resp.object, dec_read_string_owned(&dec), dec.alloc)
		case "data":
			kind := dec_peek(&dec)
			if kind == .Null {
				dec_read_null(&dec)
			} else if kind != .Array || !dec_enter_array(&dec) {
				dec.err = .Invalid_Json
			} else {
				elem_first := true
				for {
					has_elem, eerr := njson.cursor_next_elem(&dec.c, &elem_first)
					if eerr.code != .None { dec_fail(&dec, eerr); break }
					if !has_elem { break }
					item, ok := parse_model_item_value(&dec)
					if !ok { break }
					if _, aerr := append(&items, item); aerr != nil {
						free_string(item.id, dec.alloc)
						free_string(item.object, dec.alloc)
						free_string(item.owned_by, dec.alloc)
						dec.err = .Out_Of_Memory
						break
					}
				}
			}
		case: dec_skip(&dec)
		}
		if dec.err != .None { break }
	}
	dec_finish(&dec)
	if dec.err != .None { return {}, dec.err }
	resp.data = items[:]
	items_ok = true
	success = true
	return resp, .None
}
// models_list GETs /models and returns the provider's model catalog.
@(require_results) models_list :: proc (c: ^Client, api_error: ^Api_Error_Info = nil, allocator := context.allocator) -> (resp: Models_Response, err: Error) {
	alloc := resolve_allocator(allocator)
	raw, _, api_err, derr := do_request(c, .GET, "/models", nil, "", alloc)
	if derr != .None {
		deliver_api_error(api_error, &api_err)
		return {}, derr
	}
	defer free_bytes(raw, alloc)
	return parse_models_response(raw, alloc)
}
@(private) parse_file_object :: proc (body: []u8, allocator: runtime.Allocator) -> (file: File_Object, err: Error) {
	dec: Dec
	dec_init(&dec, body, allocator)
	defer dec_destroy(&dec)
	file.allocator = dec.alloc
	success := false
	defer if !success { file_object_destroy(&file) }
	if !dec_enter_object(&dec) { return {}, dec.err }
	first := true
	for {
		key, has_more := dec_next_field(&dec, &first)
		if !has_more { break }
		switch key {
		case "id": replace_owned_string(&file.id, dec_read_string_owned(&dec), dec.alloc)
		case "object": replace_owned_string(&file.object, dec_read_string_owned(&dec), dec.alloc)
		case "filename": replace_owned_string(&file.filename, dec_read_string_owned(&dec), dec.alloc)
		case "purpose": replace_owned_string(&file.purpose, dec_read_string_owned(&dec), dec.alloc)
		case "status": replace_owned_string(&file.status, dec_read_string_owned(&dec), dec.alloc)
		case "bytes": file.bytes = dec_read_i64(&dec)
		case "created_at": file.created_at = dec_read_i64(&dec)
		case: dec_skip(&dec)
		}
		if dec.err != .None { break }
	}
	dec_finish(&dec)
	if dec.err != .None { return {}, dec.err }
	success = true
	return file, .None
}
// files_upload posts one multipart/form-data file part and purpose field to /files.
@(require_results) files_upload :: proc (c: ^Client, filename: string, purpose: string, data: []u8, content_type := "application/octet-stream", api_error: ^Api_Error_Info = nil, allocator := context.allocator) -> (file: File_Object, err: Error) {
	if len(filename) == 0 || len(purpose) == 0 { return {}, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	body: [dynamic]u8
	body.allocator = alloc
	defer delete(body)
	writer: multipart.Writer
	if merr := multipart.writer_init(&writer, &body); merr != .None { return {}, map_multipart_error(merr) }
	if merr := multipart.writer_write_field(&writer, "purpose", transmute([]u8)purpose); merr != .None {
		return {}, map_multipart_error(merr)
	}
	if merr := multipart.writer_write_file(&writer, "file", filename, content_type, data); merr != .None {
		return {}, map_multipart_error(merr)
	}
	if merr := multipart.writer_close(&writer); merr != .None { return {}, map_multipart_error(merr) }
	form_type, cterr := multipart.writer_content_type(&writer, alloc)
	if cterr != .None { return {}, map_multipart_error(cterr) }
	defer delete(form_type, alloc)
	raw, _, api_err, derr := do_request(c, .POST, "/files", body[:], form_type, alloc)
	if derr != .None {
		deliver_api_error(api_error, &api_err)
		return {}, derr
	}
	defer free_bytes(raw, alloc)
	return parse_file_object(raw, alloc)
}
@(require_results) responses_create :: proc (c: ^Client, req: ^Responses_Request, api_error: ^Api_Error_Info = nil, allocator := context.allocator) -> (resp: Responses_Response, err: Error) {
	alloc := resolve_allocator(allocator)
	body, eerr := encode_responses_request(req, alloc)
	if eerr != .None { return {}, eerr }
	defer free_bytes(body, alloc)
	raw, _, api_err, derr := do_request(c, .POST, "/responses", body, "application/json", alloc)
	if derr != .None {
		deliver_api_error(api_error, &api_err)
		return {}, derr
	}
	defer free_bytes(raw, alloc)
	return parse_responses_response(raw, alloc)
}
