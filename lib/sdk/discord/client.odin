// Discord REST v10 client: auth, rate-limit headers, embeds, uploads, webhooks.
package discord

import "base:runtime"
import "core:strconv"
import "core:strings"
import "onaz:net/http"
import "onaz:net/http/multipart"

@(private) map_http_error :: proc(err: http.Error) -> Error {
	if err == nil { return .None }
	#partial switch e in err {
	case runtime.Allocator_Error: return .Out_Of_Memory
	case: return .Http_Error
	}
}

@(private) map_multipart_error :: proc(err: multipart.Error) -> Error {
	if err == .None { return .None }
	if err == .Out_Of_Memory { return .Out_Of_Memory }
	return .Invalid_Argument
}

@(private) client_pool :: proc(c: ^Client) -> ^http.Pool {
	if c == nil || c.config.no_connection_reuse { return nil }
	if c.owns_pool { return &c.pool }
	return c.config.http_options.pool
}

// client_close_idle closes every idle pooled connection and returns how many.
client_close_idle :: proc(c: ^Client) -> int { return http.pool_close_idle(client_pool(c)) }

@(private) clone_owned_bytes :: proc(text: string, allocator: runtime.Allocator) -> ([]u8, Error) {
	if len(text) == 0 { return nil, .None }
	buf, err := make([]u8, len(text), allocator)
	if err != nil { return nil, .Out_Of_Memory }
	copy(buf, text)
	return buf, .None
}

// client_init copies and defaults the configuration. Empty base_url uses
// DEFAULT_API_URL; bot_token may be empty for webhook-only clients.
@(require_results) client_init :: proc(
	c: ^Client,
	config: Config,
	allocator := context.allocator,
) -> Error {
	if c == nil { return .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	c^ = Client{allocator = alloc}
	base := config.base_url
	if len(base) == 0 { base = DEFAULT_API_URL }
	for len(base) > 1 && base[len(base) - 1] == '/' { base = base[:len(base) - 1] }
	agent := config.user_agent
	if len(agent) == 0 { agent = config.http_options.user_agent }
	if len(agent) == 0 { agent = DEFAULT_USER_AGENT }
	token_bytes, terr := clone_owned_bytes(config.bot_token, alloc)
	if terr != .None { return terr }
	c.owned_token = token_bytes
	base_bytes, berr := clone_owned_bytes(base, alloc)
	if berr != .None { client_destroy(c); return berr }
	c.owned_base = base_bytes
	agent_bytes, aerr := clone_owned_bytes(agent, alloc)
	if aerr != .None { client_destroy(c); return aerr }
	c.owned_agent = agent_bytes
	c.config = config
	c.config.bot_token = string(token_bytes)
	c.config.base_url = string(base_bytes)
	c.config.user_agent = string(agent_bytes)
	if !config.no_connection_reuse && config.http_options.pool == nil {
		http.init_pool(&c.pool, {}, alloc)
		c.owns_pool = true
	}
	return .None
}

// client_destroy frees cloned configuration, closes the pool and resets the client.
client_destroy :: proc(c: ^Client) {
	if c == nil { return }
	alloc := resolve_allocator(c.allocator)
	rate_limit_destroy(&c.last_rate_limit)
	if c.owns_pool { http.pool_close(&c.pool) }
	if len(c.owned_token) > 0 { runtime.delete(c.owned_token, alloc) }
	if len(c.owned_base) > 0 { runtime.delete(c.owned_base, alloc) }
	if len(c.owned_agent) > 0 { runtime.delete(c.owned_agent, alloc) }
	c^ = {}
}

@(private) headers_have :: proc(headers: []http.Header, name: string) -> bool {
	for h in headers {
		if http.eq_ignore_case(h.name, name) { return true }
	}
	return false
}

@(private) store_client_rate_limit :: proc(c: ^Client, rate: Rate_Limit) -> Error {
	cloned, err := rate_limit_clone(rate, c.allocator)
	if err != .None { return err }
	rate_limit_destroy(&c.last_rate_limit)
	c.last_rate_limit = cloned
	return .None
}

@(private, require_results) perform_request :: proc(
	c: ^Client,
	method: http.Method,
	url: string,
	body: []u8,
	content_type: string,
	use_auth: bool,
	allocator: runtime.Allocator,
) -> (
	resp_body: []u8,
	status: u16,
	rate: Rate_Limit,
	api_err: Api_Error_Info,
	err: Error,
) {
	if c == nil || len(url) == 0 { return nil, 0, {}, {}, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	headers: [dynamic]http.Header
	headers.allocator = alloc
	defer delete(headers)
	extra := c.config.http_options.headers
	if len(extra) > 0 {
		if _, aerr := append(&headers, ..extra); aerr != nil { return nil, 0, {}, {}, .Out_Of_Memory }
	}
	auth_buf: []u8
	defer if len(auth_buf) > 0 { runtime.delete(auth_buf, alloc) }
	if use_auth && len(c.config.bot_token) > 0 && !headers_have(headers[:], "Authorization") {
		buf, aerr := make([]u8, 4 + len(c.config.bot_token), alloc)
		if aerr != nil { return nil, 0, {}, {}, .Out_Of_Memory }
		copy(buf[:4], "Bot ")
		copy(buf[4:], c.config.bot_token)
		auth_buf = buf
		if _, aerr2 := append(&headers, http.Header{name = "Authorization", value = string(buf)}); aerr2 != nil {
			return nil, 0, {}, {}, .Out_Of_Memory
		}
	}
	if !headers_have(headers[:], "Accept") {
		if _, aerr := append(&headers, http.Header{name = "Accept", value = "application/json"}); aerr != nil {
			return nil, 0, {}, {}, .Out_Of_Memory
		}
	}
	bodyful := len(body) > 0 || method == .POST || method == .PUT || method == .PATCH || method == .QUERY
	if bodyful && len(content_type) > 0 && !headers_have(headers[:], "Content-Type") {
		if _, aerr := append(&headers, http.Header{name = "Content-Type", value = content_type}); aerr != nil {
			return nil, 0, {}, {}, .Out_Of_Memory
		}
	}
	opts := c.config.http_options
	opts.pool = client_pool(c)
	opts.user_agent = c.config.user_agent
	opts.headers = headers[:]
	res, herr := http.request(method, url, body, opts, alloc)
	defer http.result_destroy(&res)
	if herr != nil { return nil, 0, {}, {}, map_http_error(herr) }
	status = res.status
	parsed_rate, rerr := parse_rate_limit_headers(res.headers, alloc)
	if rerr != .None { return nil, status, Rate_Limit{allocator = alloc}, {}, rerr }
	if serr := store_client_rate_limit(c, parsed_rate); serr != .None {
		rate_limit_destroy(&parsed_rate)
		return nil, status, Rate_Limit{allocator = alloc}, {}, serr
	}
	raw, berr := http.body_read_all(&res, alloc)
	if berr != nil {
		rate_limit_destroy(&parsed_rate)
		return nil, status, Rate_Limit{allocator = alloc}, {}, map_http_error(berr)
	}
	if status >= 200 && status <= 299 { return raw, status, parsed_rate, {}, .None }
	info, ierr := decode_api_error(raw, status, parsed_rate, alloc)
	if len(raw) > 0 { runtime.delete(raw, alloc) }
	if ierr != .None {
		rate_limit_destroy(&parsed_rate)
		return nil, status, Rate_Limit{allocator = alloc}, {}, ierr
	}
	if status == 429 { return nil, status, parsed_rate, info, .Rate_Limited }
	return nil, status, parsed_rate, info, .Api_Error
}

@(private) deliver_api_error :: proc(dst: ^Api_Error_Info, src: ^Api_Error_Info) {
	if dst != nil {
		dst^ = src^
		src^ = {}
	} else {
		api_error_destroy(src)
	}
}

@(private) join_url :: proc(c: ^Client, parts: []string, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, c.config.base_url)
	for part in parts { strings.write_string(&b, part) }
	return strings.to_string(b)
}

@(private, require_results) build_url :: proc(
	c: ^Client,
	path_or_url: string,
	allocator: runtime.Allocator,
) -> (string, Error) {
	if len(path_or_url) == 0 { return "", .Invalid_Argument }
	b := strings.builder_make(allocator)
	if strings.has_prefix(path_or_url, "http://") || strings.has_prefix(path_or_url, "https://") {
		strings.write_string(&b, path_or_url)
		return strings.to_string(b), .None
	}
	strings.write_string(&b, c.config.base_url)
	if path_or_url[0] != '/' { strings.write_byte(&b, '/') }
	strings.write_string(&b, path_or_url)
	return strings.to_string(b), .None
}

// send_message posts a JSON message to a channel.
@(require_results) send_message :: proc(
	c: ^Client,
	channel_id: string,
	params: Message_Params,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (Message, Error) {
	if c == nil || len(channel_id) == 0 { return {}, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	body, eerr := encode_message_params(params, alloc)
	if eerr != .None { return {}, eerr }
	defer runtime.delete(body, alloc)
	url := join_url(c, []string{"/channels/", channel_id, "/messages"}, alloc)
	defer runtime.delete(url, alloc)
	raw, _, rate, api_err, err := perform_request(c, .POST, url, body, "application/json", true, alloc)
	rate_limit_destroy(&rate)
	if err != .None { deliver_api_error(error_info, &api_err); return {}, err }
	api_error_destroy(&api_err)
	defer if len(raw) > 0 { runtime.delete(raw, alloc) }
	return decode_message(raw, alloc)
}

@(private) attachment_field_name :: proc(buf: []u8, index: int) -> string {
	copy(buf[:6], "files[")
	text, ok := strconv.write_int(buf[6:], i64(index), 10)
	if !ok { return "" }
	pos := 6 + len(text)
	if pos >= len(buf) { return "" }
	buf[pos] = ']'
	return string(buf[:pos + 1])
}

// send_message_with_files uploads payload_json plus files[i] parts as multipart.
@(require_results) send_message_with_files :: proc(
	c: ^Client,
	channel_id: string,
	params: Message_Params,
	files: []File_Attachment,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (Message, Error) {
	if c == nil || len(channel_id) == 0 || len(files) == 0 { return {}, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	payload, perr := encode_message_params(params, alloc)
	if perr != .None { return {}, perr }
	defer runtime.delete(payload, alloc)
	body: [dynamic]u8
	body.allocator = alloc
	defer delete(body)
	writer: multipart.Writer
	if merr := multipart.writer_init(&writer, &body); merr != .None { return {}, map_multipart_error(merr) }
	if merr := multipart.writer_write_field(&writer, "payload_json", payload); merr != .None {
		return {}, map_multipart_error(merr)
	}
	for file, i in files {
		if len(file.filename) == 0 { return {}, .Invalid_Argument }
		name_buf: [32]u8
		field := attachment_field_name(name_buf[:], i)
		if len(field) == 0 { return {}, .Invalid_Argument }
		ctype := file.content_type
		if len(ctype) == 0 { ctype = "application/octet-stream" }
		if merr := multipart.writer_write_file(&writer, field, file.filename, ctype, file.data); merr != .None {
			return {}, map_multipart_error(merr)
		}
	}
	if merr := multipart.writer_close(&writer); merr != .None { return {}, map_multipart_error(merr) }
	form_type, cterr := multipart.writer_content_type(&writer, alloc)
	if cterr != .None { return {}, map_multipart_error(cterr) }
	defer runtime.delete(form_type, alloc)
	url := join_url(c, []string{"/channels/", channel_id, "/messages"}, alloc)
	defer runtime.delete(url, alloc)
	raw, _, rate, api_err, err := perform_request(c, .POST, url, body[:], form_type, true, alloc)
	rate_limit_destroy(&rate)
	if err != .None { deliver_api_error(error_info, &api_err); return {}, err }
	api_error_destroy(&api_err)
	defer if len(raw) > 0 { runtime.delete(raw, alloc) }
	return decode_message(raw, alloc)
}

// edit_message patches a channel message.
@(require_results) edit_message :: proc(
	c: ^Client,
	channel_id: string,
	message_id: string,
	params: Message_Params,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (Message, Error) {
	if c == nil || len(channel_id) == 0 || len(message_id) == 0 { return {}, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	body, eerr := encode_message_params(params, alloc)
	if eerr != .None { return {}, eerr }
	defer runtime.delete(body, alloc)
	url := join_url(c, []string{"/channels/", channel_id, "/messages/", message_id}, alloc)
	defer runtime.delete(url, alloc)
	raw, _, rate, api_err, err := perform_request(c, .PATCH, url, body, "application/json", true, alloc)
	rate_limit_destroy(&rate)
	if err != .None { deliver_api_error(error_info, &api_err); return {}, err }
	api_error_destroy(&api_err)
	defer if len(raw) > 0 { runtime.delete(raw, alloc) }
	return decode_message(raw, alloc)
}

// delete_message deletes one channel message.
@(require_results) delete_message :: proc(
	c: ^Client,
	channel_id: string,
	message_id: string,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> Error {
	if c == nil || len(channel_id) == 0 || len(message_id) == 0 { return .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	url := join_url(c, []string{"/channels/", channel_id, "/messages/", message_id}, alloc)
	defer runtime.delete(url, alloc)
	raw, _, rate, api_err, err := perform_request(c, .DELETE, url, nil, "", true, alloc)
	rate_limit_destroy(&rate)
	if len(raw) > 0 { runtime.delete(raw, alloc) }
	if err != .None { deliver_api_error(error_info, &api_err); return err }
	api_error_destroy(&api_err)
	return .None
}

// get_channel fetches one channel object by ID.
@(require_results) get_channel :: proc(
	c: ^Client,
	channel_id: string,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (Channel, Error) {
	if c == nil || len(channel_id) == 0 { return {}, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	url := join_url(c, []string{"/channels/", channel_id}, alloc)
	defer runtime.delete(url, alloc)
	raw, _, rate, api_err, err := perform_request(c, .GET, url, nil, "", true, alloc)
	rate_limit_destroy(&rate)
	if err != .None { deliver_api_error(error_info, &api_err); return {}, err }
	api_error_destroy(&api_err)
	defer if len(raw) > 0 { runtime.delete(raw, alloc) }
	return decode_channel(raw, alloc)
}

// register_global_command creates a global application command.
@(require_results) register_global_command :: proc(
	c: ^Client,
	application_id: string,
	command: Slash_Command,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (Slash_Command, Error) {
	if c == nil || len(application_id) == 0 { return {}, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	body, eerr := encode_slash_command(command, alloc)
	if eerr != .None { return {}, eerr }
	defer runtime.delete(body, alloc)
	url := join_url(c, []string{"/applications/", application_id, "/commands"}, alloc)
	defer runtime.delete(url, alloc)
	raw, _, rate, api_err, err := perform_request(c, .POST, url, body, "application/json", true, alloc)
	rate_limit_destroy(&rate)
	if err != .None { deliver_api_error(error_info, &api_err); return {}, err }
	api_error_destroy(&api_err)
	defer if len(raw) > 0 { runtime.delete(raw, alloc) }
	return decode_slash_command(raw, alloc)
}

// execute_webhook executes a full webhook URL without sending any bot token.
// wait=true appends ?wait=true so Discord returns the created message.
@(require_results) execute_webhook :: proc(
	c: ^Client,
	webhook_url: string,
	params: Message_Params,
	wait := false,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (Message, Error) {
	if c == nil || len(webhook_url) == 0 { return {}, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	body, eerr := encode_message_params(params, alloc)
	if eerr != .None { return {}, eerr }
	defer runtime.delete(body, alloc)
	b := strings.builder_make(alloc)
	if strings.has_prefix(webhook_url, "http://") || strings.has_prefix(webhook_url, "https://") {
		strings.write_string(&b, webhook_url)
	} else {
		strings.write_string(&b, c.config.base_url)
		if webhook_url[0] != '/' { strings.write_byte(&b, '/') }
		strings.write_string(&b, webhook_url)
	}
	if wait {
		if strings.index_byte(webhook_url, '?') >= 0 {
			strings.write_byte(&b, '&')
		} else {
			strings.write_byte(&b, '?')
		}
		strings.write_string(&b, "wait=true")
	}
	url := strings.to_string(b)
	defer runtime.delete(url, alloc)
	raw, _, rate, api_err, err := perform_request(c, .POST, url, body, "application/json", false, alloc)
	rate_limit_destroy(&rate)
	if err != .None { deliver_api_error(error_info, &api_err); return {}, err }
	api_error_destroy(&api_err)
	defer if len(raw) > 0 { runtime.delete(raw, alloc) }
	if len(raw) == 0 { return Message{allocator = alloc}, .None }
	return decode_message(raw, alloc)
}

// request_raw sends any Discord REST request. path_or_url may be relative to
// base_url or absolute. The returned body, rate and api_err are owned.
@(require_results) request_raw :: proc(
	c: ^Client,
	method: http.Method,
	path_or_url: string,
	body: []u8 = nil,
	content_type := "application/json",
	allocator := context.allocator,
) -> (
	resp_body: []u8,
	status: u16,
	rate: Rate_Limit,
	api_err: Api_Error_Info,
	err: Error,
) {
	if c == nil || len(path_or_url) == 0 { return nil, 0, {}, {}, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	url, uerr := build_url(c, path_or_url, alloc)
	if uerr != .None { return nil, 0, {}, {}, uerr }
	defer runtime.delete(url, alloc)
	return perform_request(c, method, url, body, content_type, true, alloc)
}
