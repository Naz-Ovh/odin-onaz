// HTTP client, header assembly, Messages endpoints and Models listing.
package anthropic
import "base:runtime"
import "onaz:net/http"
@(private) map_http_error :: proc(err: http.Error) -> Error {
	if err == nil { return .None }
	#partial switch e in err {
	case runtime.Allocator_Error:
		return .Out_Of_Memory
	case:
		return .Http_Error
	}
}
@(private) headers_have :: proc(headers: []http.Header, name: string) -> bool {
	for header in headers {
		if http.eq_ignore_case(header.name, name) { return true }
	}
	return false
}
@(private, require_results) client_pool :: proc(client: ^Client) -> ^http.Pool {
	if client == nil || client.config.no_connection_reuse { return nil }
	if client.owns_pool { return &client.pool }
	return client.config.http_options.pool
}
// client_close_idle closes every idle pooled connection and returns how many.
client_close_idle :: proc(client: ^Client) -> int {
	return http.pool_close_idle(client_pool(client))
}
@(private, require_results) build_headers :: proc(client: ^Client, content_type: string, stream: bool, extra_headers: []http.Header, allocator: runtime.Allocator) -> (headers: []http.Header, err: Error) {
	supplied :: proc(client: ^Client, extra: []http.Header, name: string) -> bool {
		return headers_have(client.config.extra_headers, name) ||
			headers_have(extra, name) ||
			headers_have(client.config.http_options.headers, name)
	}
	add_key := !supplied(client, extra_headers, "x-api-key")
	add_version := !supplied(client, extra_headers, "anthropic-version")
	add_beta := len(client.config.beta) > 0 && !supplied(client, extra_headers, "anthropic-beta")
	add_type := len(content_type) > 0 && !supplied(client, extra_headers, "Content-Type")
	add_accept := stream && !supplied(client, extra_headers, "Accept")
	total := int(add_key) + int(add_version) + int(add_beta) + int(add_type) + int(add_accept) +
		len(client.config.extra_headers) + len(extra_headers) + len(client.config.http_options.headers)
	if total == 0 { return nil, .None }
	h, aerr := make([]http.Header, total, allocator)
	if aerr != nil { return nil, .Out_Of_Memory }
	pos := 0
	if add_key {
		h[pos] = http.Header{name = "x-api-key", value = client.config.api_key}
		pos += 1
	}
	if add_version {
		h[pos] = http.Header{name = "anthropic-version", value = client.config.api_version}
		pos += 1
	}
	if add_beta {
		h[pos] = http.Header{name = "anthropic-beta", value = client.config.beta}
		pos += 1
	}
	if add_type {
		h[pos] = http.Header{name = "Content-Type", value = content_type}
		pos += 1
	}
	if add_accept {
		h[pos] = http.Header{name = "Accept", value = "text/event-stream"}
		pos += 1
	}
	for header in client.config.extra_headers {
		h[pos] = header
		pos += 1
	}
	for header in extra_headers {
		h[pos] = header
		pos += 1
	}
	for header in client.config.http_options.headers {
		h[pos] = header
		pos += 1
	}
	return h[:pos], .None
}
@(private, require_results) join_url :: proc(base, path: string, buf: []u8) -> (string, bool) {
	absolute := (len(path) >= 7 && path[:7] == "http://") || (len(path) >= 8 && path[:8] == "https://")
	if absolute {
		if len(path) > len(buf) { return "", false }
		copy(buf, transmute([]u8)path)
		return string(buf[:len(path)]), true
	}
	need_slash := len(path) == 0 || path[0] != '/'
	total := len(base) + len(path)
	if need_slash { total += 1 }
	if total > len(buf) { return "", false }
	copy(buf, transmute([]u8)base)
	pos := len(base)
	if need_slash {
		buf[pos] = '/'
		pos += 1
	}
	copy(buf[pos:], transmute([]u8)path)
	return string(buf[:total]), true
}
@(private, require_results) copy_response_headers :: proc(headers: []http.Header, allocator: runtime.Allocator) -> (out: []http.Header, storage: []u8, err: Error) {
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
		if len(h.name) > 0 {
			copy(storage[pos:], transmute([]u8)h.name)
			arr[i].name = string(storage[pos:pos + len(h.name)])
			pos += len(h.name)
		}
		if len(h.value) > 0 {
			copy(storage[pos:], transmute([]u8)h.value)
			arr[i].value = string(storage[pos:pos + len(h.value)])
			pos += len(h.value)
		}
	}
	return arr, storage, .None
}
@(private, require_results) find_header_value :: proc(headers: []http.Header, name: string) -> (value: string, ok: bool) {
	for header in headers {
		if http.eq_ignore_case(header.name, name) { return header.value, true }
	}
	return "", false
}
@(private, require_results) trim_ows :: proc(text: string) -> string {
	start := 0
	end := len(text)
	for start < end && (text[start] == ' ' || text[start] == '\t') { start += 1 }
	for end > start && (text[end - 1] == ' ' || text[end - 1] == '\t') { end -= 1 }
	return text[start:end]
}
@(private, require_results) parse_nonneg_i64 :: proc(text: string) -> (i64, bool) {
	s := trim_ows(text)
	if len(s) == 0 { return 0, false }
	value: i64
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' { return 0, false }
		digit := i64(c - '0')
		if value > (max(i64) - digit) / 10 { return 0, false }
		value = value * 10 + digit
	}
	return value, true
}
@(private) fill_api_error_info :: proc(error_info: ^Api_Error_Info, status: u16, headers: []http.Header, body: []u8, allocator: runtime.Allocator) -> Error {
	if error_info == nil { return .None }
	api_error_destroy(error_info)
	error_info^ = Api_Error_Info{status = status, allocator = allocator}
	if value, ok := find_header_value(headers, "request-id"); ok {
		owned, cerr := clone_owned_string(value, allocator)
		if cerr != .None { return cerr }
		error_info.request_id = owned
	}
	if value, ok := find_header_value(headers, "retry-after"); ok {
		if secs, pok := parse_nonneg_i64(value); pok { error_info.retry_after_sec = secs }
	}
	parse_api_error_body(body, error_info, allocator)
	return .None
}
@(private, require_results) perform_request :: proc(client: ^Client, method: http.Method, path: string, body: []u8, extra_headers: []http.Header, error_info: ^Api_Error_Info, copy_headers: bool, allocator: runtime.Allocator) -> (out: Raw_Response, err: Error) {
	alloc := resolve_allocator(allocator)
	out.allocator = alloc
	if client == nil || len(client.config.api_key) == 0 || len(path) == 0 { return out, .Invalid_Argument }
	url_buf: [2048]u8
	url_text, uok := join_url(client.config.base_url, path, url_buf[:])
	if !uok { return out, .Invalid_Argument }
	headers, herr := build_headers(client, "application/json", false, extra_headers, alloc)
	if herr != .None { return out, herr }
	defer if raw_data(headers) != nil {
		runtime.delete(headers, alloc)
	}
	opts := client.config.http_options
	opts.pool = client_pool(client)
	opts.headers = headers
	res, http_err := http.request(method, url_text, body, opts, alloc)
	defer http.result_destroy(&res)
	if http_err != nil { return out, map_http_error(http_err) }
	out.status = res.status
	if res.status < 200 || res.status >= 300 {
		err_body, berr := http.body_read_all(&res, alloc)
		if berr != nil && err_body != nil {
			runtime.delete(err_body, alloc)
			err_body = nil
		}
		info_err := fill_api_error_info(error_info, res.status, res.headers, err_body, alloc)
		if err_body != nil { runtime.delete(err_body, alloc) }
		if info_err != .None { return out, info_err }
		return out, .Api_Error
	}
	body_bytes, body_err := http.body_read_all(&res, alloc)
	if body_err != nil { return out, map_http_error(body_err) }
	out.body = body_bytes
	if copy_headers {
		headers_copy, storage, cerr := copy_response_headers(res.headers, alloc)
		if cerr != .None {
			if out.body != nil {
				runtime.delete(out.body, alloc)
				out.body = nil
			}
			return out, cerr
		}
		out.headers = headers_copy
		out.header_storage = storage
	}
	return out, .None
}
// client_init configures a client and copies config strings for its lifetime.
@(require_results) client_init :: proc(client: ^Client, config: Config, allocator := context.allocator) -> Error {
	if client == nil { return .Invalid_Argument }
	client^ = Client{}
	alloc := resolve_allocator(allocator)
	if len(config.api_key) == 0 { return .Invalid_Argument }
	base := config.base_url
	if len(base) == 0 { base = DEFAULT_BASE_URL }
	for len(base) > 1 && base[len(base) - 1] == '/' { base = base[:len(base) - 1] }
	if len(base) == 0 { return .Invalid_Argument }
	version := config.api_version
	if len(version) == 0 { version = DEFAULT_API_VERSION }
	key_owned, kerr := clone_owned_string(config.api_key, alloc)
	if kerr != .None { return kerr }
	base_owned, berr := clone_owned_string(base, alloc)
	if berr != .None {
		free_owned_string(key_owned, alloc)
		return berr
	}
	ver_owned, verr := clone_owned_string(version, alloc)
	if verr != .None {
		free_owned_string(key_owned, alloc)
		free_owned_string(base_owned, alloc)
		return verr
	}
	beta_owned, betae := clone_owned_string(config.beta, alloc)
	if betae != .None {
		free_owned_string(key_owned, alloc)
		free_owned_string(base_owned, alloc)
		free_owned_string(ver_owned, alloc)
		return betae
	}
	client.config = Config{
		api_key             = key_owned,
		base_url            = base_owned,
		api_version         = ver_owned,
		beta                = beta_owned,
		extra_headers       = config.extra_headers,
		http_options        = config.http_options,
		no_connection_reuse = config.no_connection_reuse,
	}
	client.allocator = alloc
	if !config.no_connection_reuse && config.http_options.pool == nil {
		http.init_pool(&client.pool, {}, alloc)
		client.owns_pool = true
	}
	return .None
}
// client_destroy releases strings, pooled connections and all client storage; safe on zero/nil.
client_destroy :: proc(client: ^Client) {
	if client == nil { return }
	alloc := resolve_allocator(client.allocator)
	if client.owns_pool { http.pool_close(&client.pool) }
	free_owned_string(client.config.api_key, alloc)
	free_owned_string(client.config.base_url, alloc)
	free_owned_string(client.config.api_version, alloc)
	free_owned_string(client.config.beta, alloc)
	client^ = Client{}
}
// do_request sends one raw request relative to base_url and returns copied headers/body.
@(require_results) do_request :: proc(client: ^Client, method: http.Method, path: string, body: []u8 = nil, extra_headers: []http.Header = nil, error_info: ^Api_Error_Info = nil, allocator := context.allocator) -> (Raw_Response, Error) {
	alloc := resolve_allocator(allocator)
	if error_info != nil { error_info.allocator = alloc }
	return perform_request(client, method, path, body, extra_headers, error_info, true, alloc)
}
// messages_create performs a synchronous POST /v1/messages request.
@(require_results) messages_create :: proc(client: ^Client, req: ^Message_Request, error_info: ^Api_Error_Info = nil, allocator := context.allocator) -> (resp: Message_Response, err: Error) {
	alloc := resolve_allocator(allocator)
	if error_info != nil { error_info.allocator = alloc }
	body, eerr := encode_message_request(req, alloc)
	if eerr != .None {
		return Message_Response{allocator = alloc}, eerr
	}
	defer runtime.delete(body, alloc)
	raw, rerr := perform_request(client, .POST, "/v1/messages", body, nil, error_info, false, alloc)
	if rerr != .None {
		return Message_Response{allocator = alloc}, rerr
	}
	defer raw_response_destroy(&raw)
	return parse_message_response(raw.body, alloc)
}
@(private, require_results) parse_count_tokens_response :: proc(body: []u8, allocator: runtime.Allocator) -> (i64, Error) {
	dec: Dec
	dec_init(&dec, body, allocator)
	defer dec_destroy(&dec)
	if dec_peek(&dec) != .Object || dec.err != .None {
		if dec.err != .None { return 0, dec.err }
		return 0, .Invalid_Json
	}
	if !dec_enter_object(&dec) { return 0, dec.err }
	value: i64
	found := false
	first := true
	for {
		key, more := dec_next_field(&dec, &first)
		if dec.err != .None { return 0, dec.err }
		if !more { break }
		if key == "input_tokens" {
			value = dec_read_i64(&dec)
			found = true
		} else {
			dec_skip(&dec)
		}
	}
	dec_finish(&dec)
	if dec.err != .None { return 0, dec.err }
	if !found { return 0, .Invalid_Json }
	return value, .None
}
// messages_count_tokens calls POST /v1/messages/count_tokens.
@(require_results) messages_count_tokens :: proc(client: ^Client, req: ^Message_Request, error_info: ^Api_Error_Info = nil, allocator := context.allocator) -> (input_tokens: i64, err: Error) {
	alloc := resolve_allocator(allocator)
	if error_info != nil { error_info.allocator = alloc }
	body, eerr := encode_count_tokens_request(req, alloc)
	if eerr != .None { return 0, eerr }
	defer runtime.delete(body, alloc)
	raw, rerr := perform_request(client, .POST, "/v1/messages/count_tokens", body, nil, error_info, false, alloc)
	if rerr != .None { return 0, rerr }
	defer raw_response_destroy(&raw)
	return parse_count_tokens_response(raw.body, alloc)
}
@(private) append_text :: proc(buf: []u8, pos: ^int, text: string) -> bool {
	if len(text) > len(buf) - pos^ { return false }
	copy(buf[pos^:], transmute([]u8)text)
	pos^ += len(text)
	return true
}
@(private) append_u64_dec :: proc(buf: []u8, pos: ^int, value: int) -> bool {
	tmp: [32]u8
	n := 0
	v := value
	if v == 0 {
		tmp[n] = '0'
		n = 1
	} else {
		for v > 0 {
			tmp[n] = u8('0' + v % 10)
			v /= 10
			n += 1
		}
	}
	if n > len(buf) - pos^ { return false }
	for i in 0 ..< n { buf[pos^ + i] = tmp[n - 1 - i] }
	pos^ += n
	return true
}
@(private) append_sep_key :: proc(buf: []u8, pos: ^int, sep: u8, key: string) -> bool {
	if len(buf) <= pos^ { return false }
	buf[pos^] = sep
	pos^ += 1
	return append_text(buf, pos, key)
}
@(private, require_results) build_models_path :: proc(params: List_Models_Params, buf: []u8) -> (string, bool) {
	pos := 0
	if !append_text(buf, &pos, "/v1/models") { return "", false }
	sep := u8('?')
	if params.limit > 0 {
		if !append_sep_key(buf, &pos, sep, "limit=") || !append_u64_dec(buf, &pos, params.limit) { return "", false }
		sep = '&'
	}
	if len(params.after_id) > 0 {
		if !append_sep_key(buf, &pos, sep, "after_id=") || !append_text(buf, &pos, params.after_id) { return "", false }
		sep = '&'
	}
	if len(params.before_id) > 0 {
		if !append_sep_key(buf, &pos, sep, "before_id=") || !append_text(buf, &pos, params.before_id) { return "", false }
	}
	return string(buf[:pos]), true
}
@(private) parse_model_object :: proc(dec: ^Dec) -> (info: Model_Info, ok: bool) {
	if !dec_enter_object(dec) {
		return {}, false
	}
	success := false
	defer if !success {
		free_owned_string(info.type, dec.alloc)
		free_owned_string(info.id, dec.alloc)
		free_owned_string(info.display_name, dec.alloc)
		free_owned_string(info.created_at, dec.alloc)
	}
	first := true
	for {
		key, more := dec_next_field(dec, &first)
		if dec.err != .None {
			return {}, false
		}
		if !more { break }
		switch key {
		case "type":
			replace_owned_string(&info.type, dec_read_string_owned(dec), dec.alloc)
		case "id":
			replace_owned_string(&info.id, dec_read_string_owned(dec), dec.alloc)
		case "display_name":
			replace_owned_string(&info.display_name, dec_read_string_owned(dec), dec.alloc)
		case "created_at":
			replace_owned_string(&info.created_at, dec_read_string_owned(dec), dec.alloc)
		case:
			dec_skip(dec)
		}
		if dec.err != .None {
			return {}, false
		}
	}
	success = dec.err == .None
	return info, success
}
@(private, require_results) parse_models_response :: proc(body: []u8, allocator: runtime.Allocator) -> (resp: Models_Response, err: Error) {
	alloc := resolve_allocator(allocator)
	resp.allocator = alloc
	dec: Dec
	dec_init(&dec, body, alloc)
	defer dec_destroy(&dec)
	if dec_peek(&dec) != .Object || dec.err != .None {
		if dec.err != .None {
			return Models_Response{allocator = alloc}, dec.err
		}
		return Models_Response{allocator = alloc}, .Invalid_Json
	}
	if !dec_enter_object(&dec) {
		return Models_Response{allocator = alloc}, .Invalid_Json
	}
	list: [dynamic]Model_Info
	list.allocator = alloc
	defer if raw_data(list) != nil {
		runtime.delete(list[:], alloc)
	}
	first := true
	for {
		key, more := dec_next_field(&dec, &first)
		if dec.err != .None { break }
		if !more { break }
		switch key {
		case "data":
			if dec_peek(&dec) != .Array || !dec_enter_array(&dec) {
				dec.err = .Invalid_Json
				break
			}
			elem_first := true
			for {
				if !dec_next_elem(&dec, &elem_first) { break }
				item, iok := parse_model_object(&dec)
				if !iok { break }
				if _, aerr := append(&list, item); aerr != nil {
					free_owned_string(item.type, alloc)
					free_owned_string(item.id, alloc)
					free_owned_string(item.display_name, alloc)
					free_owned_string(item.created_at, alloc)
					dec.err = .Out_Of_Memory
					break
				}
			}
		case "has_more":
			resp.has_more = dec_read_bool(&dec)
		case "first_id":
			replace_owned_string(&resp.first_id, dec_read_string_owned(&dec), alloc)
		case "last_id":
			replace_owned_string(&resp.last_id, dec_read_string_owned(&dec), alloc)
		case:
			dec_skip(&dec)
		}
	}
	dec_finish(&dec)
	if dec.err != .None {
		for item in list {
			free_owned_string(item.type, alloc)
			free_owned_string(item.id, alloc)
			free_owned_string(item.display_name, alloc)
			free_owned_string(item.created_at, alloc)
		}
		free_owned_string(resp.first_id, alloc)
		free_owned_string(resp.last_id, alloc)
		return Models_Response{allocator = alloc}, dec.err
	}
	resp.data = list[:]
	list = nil
	return resp, .None
}
// list_models calls GET /v1/models with optional pagination filters.
@(require_results) list_models :: proc(client: ^Client, params := List_Models_Params{}, error_info: ^Api_Error_Info = nil, allocator := context.allocator) -> (resp: Models_Response, err: Error) {
	alloc := resolve_allocator(allocator)
	if error_info != nil { error_info.allocator = alloc }
	if params.limit < 0 {
		return Models_Response{allocator = alloc}, .Invalid_Argument
	}
	path_buf: [1024]u8
	path, pok := build_models_path(params, path_buf[:])
	if !pok {
		return Models_Response{allocator = alloc}, .Invalid_Argument
	}
	raw, rerr := perform_request(client, .GET, path, nil, nil, error_info, false, alloc)
	if rerr != .None {
		return Models_Response{allocator = alloc}, rerr
	}
	defer raw_response_destroy(&raw)
	return parse_models_response(raw.body, alloc)
}
