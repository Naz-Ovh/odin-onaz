// HTTP transport, multipart media uploads and typed Bot API endpoints for
// onaz:sdk/telegram.
package telegram

import "base:runtime"
import "core:strconv"
import "onaz:net/http"
import "onaz:net/http/multipart"

@(private, require_results)
map_http_error :: proc(err: http.Error) -> Error {
	if err == nil { return .None }
	#partial switch _ in err {
	case runtime.Allocator_Error:
		return .Out_Of_Memory
	case:
		return .Http_Error
	}
}

@(private, require_results)
map_multipart_error :: proc(err: multipart.Error) -> Error {
	if err == .None { return .None }
	return .Out_Of_Memory if err == .Out_Of_Memory else .Invalid_Argument
}

@(private, require_results)
clone_owned_string :: proc(text: string, allocator: runtime.Allocator) -> (string, Error) {
	if len(text) == 0 { return "", .None }
	buf, aerr := make([]u8, len(text), allocator)
	if aerr != nil { return "", .Out_Of_Memory }
	copy(buf, text)
	return string(buf), .None
}

@(private, require_results)
token_is_valid :: proc(token: string) -> bool {
	for c in token {
		if c <= 0x20 || c >= 0x7f || c == '/' || c == '?' || c == '#' { return false }
	}
	return len(token) > 0
}

// client_init clones token and base_url, trims trailing slashes and stores the
// copied config. Empty base_url selects DEFAULT_BASE_URL.
@(require_results)
client_init :: proc(c: ^Client, config: Config, allocator := context.allocator) -> Error {
	if c == nil || !token_is_valid(config.token) { return .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	base := config.base_url
	if len(base) == 0 { base = DEFAULT_BASE_URL }
	for len(base) > 0 && base[len(base) - 1] == '/' { base = base[:len(base) - 1] }
	if len(base) == 0 { return .Invalid_Argument }
	token, terr := clone_owned_string(config.token, alloc)
	if terr != .None { return terr }
	owned_base, berr := clone_owned_string(base, alloc)
	if berr != .None {
		free_string(token, alloc)
		return berr
	}
	cfg := config
	cfg.token = token
	cfg.base_url = owned_base
	c^ = Client{config = cfg, allocator = alloc}
	if !config.no_connection_reuse && config.http_options.pool == nil {
		http.init_pool(&c.pool, {}, alloc)
		c.owns_pool = true
	}
	return .None
}

@(private, require_results)
client_pool :: proc(c: ^Client) -> ^http.Pool {
	if c == nil || c.config.no_connection_reuse { return nil }
	if c.owns_pool { return &c.pool }
	return c.config.http_options.pool
}

// client_close_idle closes every idle pooled connection and returns how many.
client_close_idle :: proc(c: ^Client) -> int { return http.pool_close_idle(client_pool(c)) }

// client_destroy frees the cloned token/base_url, closes the pool and resets the client.
client_destroy :: proc(c: ^Client) {
	if c == nil { return }
	alloc := resolve_allocator(c.allocator)
	if c.owns_pool { http.pool_close(&c.pool) }
	free_string(c.config.token, alloc)
	free_string(c.config.base_url, alloc)
	c^ = {}
}

@(private, require_results)
method_name_is_valid :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > 128 { return false }
	for c in name {
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' {
			continue
		}
		return false
	}
	return true
}

@(private, require_results)
build_method_url :: proc(c: ^Client, method_name: string, allocator: runtime.Allocator) -> ([]u8, Error) {
	base := c.config.base_url
	token := c.config.token
	total := len(base)
	if total > max(int) - 4 { return nil, .Invalid_Argument }
	total += 4
	if len(token) > max(int) - total { return nil, .Invalid_Argument }
	total += len(token)
	if total >= max(int) { return nil, .Invalid_Argument }
	total += 1
	if len(method_name) > max(int) - total { return nil, .Invalid_Argument }
	total += len(method_name)
	out, aerr := make([]u8, total, allocator)
	if aerr != nil { return nil, .Out_Of_Memory }
	pos := 0
	copy(out[pos:], base); pos += len(base)
	copy(out[pos:], "/bot"); pos += 4
	copy(out[pos:], token); pos += len(token)
	out[pos] = '/'; pos += 1
	copy(out[pos:], method_name)
	return out, .None
}

@(private, require_results)
build_request_headers :: proc(
	c: ^Client,
	content_type: string,
	allocator: runtime.Allocator,
) -> (
	headers: []http.Header,
	err: Error,
) {
	extra := c.config.http_options.headers
	need_ct := len(content_type) > 0
	if need_ct {
		for h in extra {
			if http.eq_ignore_case(h.name, "Content-Type") { need_ct = false; break }
		}
	}
	total := len(extra) + int(need_ct)
	if total == 0 { return nil, .None }
	out, aerr := make([]http.Header, total, allocator)
	if aerr != nil { return nil, .Out_Of_Memory }
	copy(out, extra)
	if need_ct { out[len(extra)] = http.Header{name = "Content-Type", value = content_type} }
	return out, .None
}

@(private)
deliver_api_error :: proc(dst: ^Api_Error_Info, src: ^Api_Error_Info) {
	if dst == nil {
		api_error_destroy(src)
		return
	}
	dst^ = src^
	src^ = Api_Error_Info{}
}

@(private, require_results)
perform_call :: proc(
	c: ^Client,
	method_name: string,
	body: []u8,
	content_type: string,
	allocator: runtime.Allocator,
) -> (
	result_json: []u8,
	api_err: Api_Error_Info,
	err: Error,
) {
	alloc := resolve_allocator(allocator)
	if c == nil || len(c.config.token) == 0 || len(c.config.base_url) == 0 || !method_name_is_valid(method_name) {
		return nil, {}, .Invalid_Argument
	}
	url, uerr := build_method_url(c, method_name, alloc)
	if uerr != .None { return nil, {}, uerr }
	defer delete(url, alloc)
	headers, herr := build_request_headers(c, content_type, alloc)
	if herr != .None { return nil, {}, herr }
	defer if headers != nil { delete(headers, alloc) }
	opts := c.config.http_options
	opts.pool = client_pool(c)
	opts.headers = headers
	res, http_err := http.request(.POST, string(url), body, opts, alloc)
	defer http.result_destroy(&res)
	if http_err != nil { return nil, {}, map_http_error(http_err) }
	resp_body, berr := http.body_read_all(&res, alloc)
	if berr != nil { return nil, {}, map_http_error(berr) }
	defer if resp_body != nil { delete(resp_body, alloc) }
	env, info, eerr := parse_envelope(resp_body, alloc)
	info.http_status = res.status
	if eerr != .None {
		if eerr == .Out_Of_Memory { return nil, info, eerr }
		api_error_destroy(&info)
		if res.status < 200 || res.status > 299 {
			return nil, Api_Error_Info{
				error_code  = int(res.status),
				http_status = res.status,
				allocator   = alloc,
			}, .Api_Error
		}
		return nil, Api_Error_Info{allocator = alloc}, eerr
	}
	if !env.ok || res.status < 200 || res.status > 299 {
		if info.error_code == 0 || env.ok { info.error_code = int(res.status) }
		return nil, info, .Api_Error
	}
	if !env.has_result {
		api_error_destroy(&info)
		return nil, Api_Error_Info{allocator = alloc}, .Invalid_Json
	}
	free_string(info.description, alloc)
	info.description = ""
	out, aerr := make([]u8, len(env.result_json), alloc)
	if aerr != nil { return nil, Api_Error_Info{allocator = alloc}, .Out_Of_Memory }
	copy(out, env.result_json)
	return out, {}, .None
}

// call_method posts json_body to the Bot API method and returns a cloned JSON
// result. On Api_Error, api_err holds the parsed Telegram error envelope.
@(require_results)
call_method :: proc(
	c: ^Client,
	method_name: string,
	json_body: []u8,
	allocator := context.allocator,
) -> (
	result_json: []u8,
	api_err: Api_Error_Info,
	err: Error,
) {
	content_type := "application/json" if len(json_body) > 0 else ""
	return perform_call(c, method_name, json_body, content_type, allocator)
}

// get_me returns the bot account for the configured token.
@(require_results)
get_me :: proc(c: ^Client, api_error: ^Api_Error_Info = nil, allocator := context.allocator) -> (User, Error) {
	raw, api_err, cerr := call_method(c, "getMe", nil, allocator)
	if cerr != .None { deliver_api_error(api_error, &api_err); return {}, cerr }
	defer free_bytes(raw, allocator)
	return decode_user_result(raw, resolve_allocator(allocator))
}

// send_message sends a text message, optionally with an inline keyboard.
@(require_results)
send_message :: proc(
	c: ^Client,
	chat_id: i64,
	text: string,
	reply_markup: Inline_Keyboard_Markup = {},
	api_error: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (Message, Error) {
	body, berr := encode_send_message(chat_id, text, reply_markup, allocator)
	if berr != .None { return {}, berr }
	defer free_bytes(body, allocator)
	raw, api_err, cerr := call_method(c, "sendMessage", body, allocator)
	if cerr != .None { deliver_api_error(api_error, &api_err); return {}, cerr }
	defer free_bytes(raw, allocator)
	return decode_message_result(raw, resolve_allocator(allocator))
}

// edit_message_text edits a text message, optionally replacing its markup.
@(require_results)
edit_message_text :: proc(
	c: ^Client,
	chat_id, message_id: i64,
	text: string,
	reply_markup: Inline_Keyboard_Markup = {},
	api_error: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (Message, Error) {
	body, berr := encode_edit_message_text(chat_id, message_id, text, reply_markup, allocator)
	if berr != .None { return {}, berr }
	defer free_bytes(body, allocator)
	raw, api_err, cerr := call_method(c, "editMessageText", body, allocator)
	if cerr != .None { deliver_api_error(api_error, &api_err); return {}, cerr }
	defer free_bytes(raw, allocator)
	return decode_message_result(raw, resolve_allocator(allocator))
}

// delete_message deletes one message by chat and message id.
@(require_results)
delete_message :: proc(
	c: ^Client,
	chat_id, message_id: i64,
	api_error: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (bool, Error) {
	body, berr := encode_delete_message(chat_id, message_id, allocator)
	if berr != .None { return false, berr }
	defer free_bytes(body, allocator)
	raw, api_err, cerr := call_method(c, "deleteMessage", body, allocator)
	if cerr != .None { deliver_api_error(api_error, &api_err); return false, cerr }
	defer free_bytes(raw, allocator)
	return decode_bool_result(raw, resolve_allocator(allocator))
}

// answer_callback_query answers a callback query id, optionally showing an alert.
@(require_results)
answer_callback_query :: proc(
	c: ^Client,
	callback_query_id: string,
	text := "",
	show_alert := false,
	api_error: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (bool, Error) {
	body, berr := encode_answer_callback_query(callback_query_id, text, show_alert, allocator)
	if berr != .None { return false, berr }
	defer free_bytes(body, allocator)
	raw, api_err, cerr := call_method(c, "answerCallbackQuery", body, allocator)
	if cerr != .None { deliver_api_error(api_error, &api_err); return false, cerr }
	defer free_bytes(raw, allocator)
	return decode_bool_result(raw, resolve_allocator(allocator))
}

// get_updates long-polls pending updates since offset.
@(require_results)
get_updates :: proc(
	c: ^Client,
	offset: i64 = 0,
	timeout_sec := 0,
	limit := 0,
	api_error: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> ([]Update, Error) {
	body, berr := encode_get_updates(offset, timeout_sec, limit, allocator)
	if berr != .None { return nil, berr }
	defer free_bytes(body, allocator)
	raw, api_err, cerr := call_method(c, "getUpdates", body, allocator)
	if cerr != .None { deliver_api_error(api_error, &api_err); return nil, cerr }
	defer free_bytes(raw, allocator)
	return parse_updates_result(raw, resolve_allocator(allocator))
}

// set_webhook registers a webhook URL and optional secret token.
@(require_results)
set_webhook :: proc(
	c: ^Client,
	url: string,
	secret_token := "",
	drop_pending_updates := false,
	api_error: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (bool, Error) {
	body, berr := encode_set_webhook(url, secret_token, drop_pending_updates, allocator)
	if berr != .None { return false, berr }
	defer free_bytes(body, allocator)
	raw, api_err, cerr := call_method(c, "setWebhook", body, allocator)
	if cerr != .None { deliver_api_error(api_error, &api_err); return false, cerr }
	defer free_bytes(raw, allocator)
	return decode_bool_result(raw, resolve_allocator(allocator))
}

// delete_webhook removes the webhook, optionally dropping pending updates.
@(require_results)
delete_webhook :: proc(
	c: ^Client,
	drop_pending_updates := false,
	api_error: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (bool, Error) {
	body, berr := encode_delete_webhook(drop_pending_updates, allocator)
	if berr != .None { return false, berr }
	defer free_bytes(body, allocator)
	raw, api_err, cerr := call_method(c, "deleteWebhook", body, allocator)
	if cerr != .None { deliver_api_error(api_error, &api_err); return false, cerr }
	defer free_bytes(raw, allocator)
	return decode_bool_result(raw, resolve_allocator(allocator))
}

@(private, require_results)
send_media_file :: proc(
	c: ^Client,
	method_name, file_field: string,
	chat_id: i64,
	filename: string,
	data: []u8,
	caption: string,
	reply_markup: Inline_Keyboard_Markup,
	api_error: ^Api_Error_Info,
	allocator: runtime.Allocator,
) -> (Message, Error) {
	if chat_id == 0 || len(filename) == 0 { return {}, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	body: [dynamic]u8
	body.allocator = alloc
	defer delete(body)
	writer: multipart.Writer
	if merr := multipart.writer_init(&writer, &body); merr != .None { return {}, map_multipart_error(merr) }
	chat_buf: [32]u8
	chat_text, chat_ok := strconv.write_int(chat_buf[:], chat_id, 10)
	if !chat_ok { return {}, .Invalid_Argument }
	if merr := multipart.writer_write_field(&writer, "chat_id", transmute([]u8)chat_text); merr != .None {
		return {}, map_multipart_error(merr)
	}
	if len(caption) > 0 {
		if merr := multipart.writer_write_field(&writer, "caption", transmute([]u8)caption); merr != .None {
			return {}, map_multipart_error(merr)
		}
	}
	if len(reply_markup.rows) > 0 {
		markup_json, merr2 := encode_inline_keyboard(reply_markup, alloc)
		if merr2 != .None { return {}, merr2 }
		defer free_bytes(markup_json, alloc)
		if merr := multipart.writer_write_field(&writer, "reply_markup", markup_json); merr != .None {
			return {}, map_multipart_error(merr)
		}
	}
	if merr := multipart.writer_write_file(&writer, file_field, filename, "application/octet-stream", data); merr != .None {
		return {}, map_multipart_error(merr)
	}
	if merr := multipart.writer_close(&writer); merr != .None { return {}, map_multipart_error(merr) }
	form_type, cterr := multipart.writer_content_type(&writer, alloc)
	if cterr != .None { return {}, map_multipart_error(cterr) }
	defer free_string(form_type, alloc)
	raw, api_err, cerr := perform_call(c, method_name, body[:], form_type, alloc)
	if cerr != .None { deliver_api_error(api_error, &api_err); return {}, cerr }
	defer free_bytes(raw, alloc)
	return decode_message_result(raw, alloc)
}

// send_photo uploads image bytes as multipart/form-data field "photo".
@(require_results)
send_photo :: proc(
	c: ^Client,
	chat_id: i64,
	filename: string,
	data: []u8,
	caption := "",
	reply_markup: Inline_Keyboard_Markup = {},
	api_error: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (Message, Error) {
	return send_media_file(c, "sendPhoto", "photo", chat_id, filename, data, caption, reply_markup, api_error, allocator)
}

// send_document uploads file bytes as multipart/form-data field "document".
@(require_results)
send_document :: proc(
	c: ^Client,
	chat_id: i64,
	filename: string,
	data: []u8,
	caption := "",
	reply_markup: Inline_Keyboard_Markup = {},
	api_error: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (Message, Error) {
	return send_media_file(c, "sendDocument", "document", chat_id, filename, data, caption, reply_markup, api_error, allocator)
}
