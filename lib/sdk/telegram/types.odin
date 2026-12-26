// Public types, errors, owning destructors and JSON request builders for
// onaz:sdk/telegram.
package telegram

import "base:runtime"
import "onaz:encoding/njson"
import "onaz:net/http"

DEFAULT_BASE_URL :: "https://api.telegram.org"

Error :: enum u8 {
	None,
	Invalid_Argument,
	Http_Error,
	Api_Error,
	Invalid_Json,
	Out_Of_Memory,
}

// Config holds the bot token, optional API base URL and transport options.
// client_init clones token and base_url; http_options is borrowed.
Config :: struct {
	token:               string,
	base_url:            string,
	http_options:        http.Options,
	no_connection_reuse: bool,
}

// Client is a configured Telegram Bot API client; zero value is valid but
// unusable until client_init succeeds.
Client :: struct {
	config:    Config,
	pool:      http.Pool, // internally locked; concurrent requests may share a Client with per-thread allocators.
	allocator: runtime.Allocator,
	owns_pool: bool,
}

// Inline_Keyboard_Button is one inline keyboard button; empty fields are omitted.
Inline_Keyboard_Button :: struct {
	text:                             string,
	url:                              string,
	callback_data:                    string,
	switch_inline_query:              string,
	switch_inline_query_current_chat: string,
}

// Inline_Keyboard_Markup lays out buttons as an array of rows.
Inline_Keyboard_Markup :: struct {
	rows: [][]Inline_Keyboard_Button,
}

// User is a Telegram user or bot account.
User :: struct {
	id:            i64,
	is_bot:        bool,
	first_name:    string,
	last_name:     string,
	username:      string,
	language_code: string,
	allocator:     runtime.Allocator,
}

// Chat is a Telegram private, group or channel chat.
Chat :: struct {
	id:         i64,
	type:       string,
	title:      string,
	username:   string,
	first_name: string,
	last_name:  string,
	allocator:  runtime.Allocator,
}

// Message is the core Telegram message subset returned by send/edit methods.
Message :: struct {
	message_id: i64,
	date:       i64,
	chat:       Chat,
	from:       User,
	text:       string,
	caption:    string,
	allocator:  runtime.Allocator,
}

// Callback_Query is an inline keyboard callback update payload.
Callback_Query :: struct {
	id:           string,
	from:         User,
	message:      Message,
	has_message:  bool,
	chat_instance: string,
	data:         string,
	allocator:    runtime.Allocator,
}

// Update is one Telegram update. has_* flags distinguish absent payloads from
// zero-value objects.
Update :: struct {
	update_id:            i64,
	message:              Message,
	has_message:          bool,
	edited_message:       Message,
	has_edited_message:   bool,
	callback_query:       Callback_Query,
	has_callback_query:   bool,
	allocator:            runtime.Allocator,
}

// Api_Error_Info is Telegram's error envelope plus HTTP status context.
Api_Error_Info :: struct {
	error_code:  int,
	description: string,
	retry_after: int,
	http_status: u16,
	allocator:   runtime.Allocator,
}

// resolve_allocator returns context.allocator for a zero allocator value.
@(private)
resolve_allocator :: proc(allocator: runtime.Allocator) -> runtime.Allocator {
	if allocator.procedure == nil {
		return context.allocator
	}
	return allocator
}

// free_string releases one owned string; empty strings carry no allocation.
@(private)
free_string :: proc(s: string, allocator: runtime.Allocator) {
	if len(s) == 0 {
		return
	}
	runtime.delete(s, resolve_allocator(allocator))
}

// replace_owned_string frees a previous value before storing a new owned string.
@(private)
replace_owned_string :: proc(dst: ^string, value: string, allocator: runtime.Allocator) {
	free_string(dst^, allocator)
	dst^ = value
}

// free_bytes releases an owned byte slice if it has storage.
@(private)
free_bytes :: proc(data: []u8, allocator: runtime.Allocator) {
	if raw_data(data) == nil {
		return
	}
	runtime.delete(data, resolve_allocator(allocator))
}

// user_destroy frees a User and resets it.
user_destroy :: proc(user: ^User) {
	if user == nil {
		return
	}
	alloc := resolve_allocator(user.allocator)
	free_string(user.first_name, alloc)
	free_string(user.last_name, alloc)
	free_string(user.username, alloc)
	free_string(user.language_code, alloc)
	user^ = User{allocator = alloc}
}

// chat_destroy frees a Chat and resets it.
chat_destroy :: proc(chat: ^Chat) {
	if chat == nil {
		return
	}
	alloc := resolve_allocator(chat.allocator)
	free_string(chat.type, alloc)
	free_string(chat.title, alloc)
	free_string(chat.username, alloc)
	free_string(chat.first_name, alloc)
	free_string(chat.last_name, alloc)
	chat^ = Chat{allocator = alloc}
}

// message_destroy frees a Message and its nested chat/user strings.
message_destroy :: proc(message: ^Message) {
	if message == nil {
		return
	}
	alloc := resolve_allocator(message.allocator)
	free_string(message.text, alloc)
	free_string(message.caption, alloc)
	chat_destroy(&message.chat)
	user_destroy(&message.from)
	message^ = Message{allocator = alloc}
}

// callback_query_destroy frees a Callback_Query and resets it.
callback_query_destroy :: proc(query: ^Callback_Query) {
	if query == nil {
		return
	}
	alloc := resolve_allocator(query.allocator)
	free_string(query.id, alloc)
	free_string(query.chat_instance, alloc)
	free_string(query.data, alloc)
	user_destroy(&query.from)
	message_destroy(&query.message)
	query^ = Callback_Query{allocator = alloc}
}

// update_destroy frees an Update and all nested payloads.
update_destroy :: proc(update: ^Update) {
	if update == nil {
		return
	}
	alloc := resolve_allocator(update.allocator)
	message_destroy(&update.message)
	message_destroy(&update.edited_message)
	callback_query_destroy(&update.callback_query)
	update^ = Update{allocator = alloc}
}

// updates_destroy frees every Update and the backing slice.
updates_destroy :: proc(updates: []Update) {
	if raw_data(updates) == nil {
		return
	}
	for &update in updates {
		update_destroy(&update)
	}
	alloc := context.allocator
	if len(updates) > 0 {
		alloc = resolve_allocator(updates[0].allocator)
	}
	runtime.delete(updates, alloc)
}

// api_error_destroy frees an Api_Error_Info and resets it.
api_error_destroy :: proc(info: ^Api_Error_Info) {
	if info == nil {
		return
	}
	alloc := resolve_allocator(info.allocator)
	free_string(info.description, alloc)
	info^ = Api_Error_Info{allocator = alloc}
}

@(private) Jw :: struct {
	buf:    ^[dynamic]u8,
	failed: bool,
}

@(private) jw_put :: proc(w: ^Jw, text: string) {
	if w.failed || len(text) == 0 { return }
	if _, aerr := append(w.buf, ..transmute([]u8)text); aerr != nil { w.failed = true }
}

@(private) jw_byte :: proc(w: ^Jw, b: u8) {
	if w.failed { return }
	if _, aerr := append(w.buf, b); aerr != nil { w.failed = true }
}

@(private) jw_key :: proc(w: ^Jw, first: ^bool, key: string) {
	if !first^ { jw_byte(w, ',') }
	first^ = false
	jw_str(w, key)
	jw_byte(w, ':')
}

@(private) jw_str :: proc(w: ^Jw, text: string) {
	if w.failed { return }
	if njson.marshal_to_buffer(w.buf, text) != .None { w.failed = true }
}

@(private) jw_i64 :: proc(w: ^Jw, value: i64) {
	if w.failed { return }
	if njson.marshal_to_buffer(w.buf, value) != .None { w.failed = true }
}

@(private) jw_bool :: proc(w: ^Jw, value: bool) {
	if w.failed { return }
	if njson.marshal_to_buffer(w.buf, value) != .None { w.failed = true }
}

@(private, require_results)
finish_encode :: proc(buf: ^[dynamic]u8, failed: bool) -> ([]u8, Error) {
	if failed { delete(buf^); return nil, .Out_Of_Memory }
	return buf[:], .None
}

@(private)
write_keyboard_button :: proc(w: ^Jw, button: Inline_Keyboard_Button) {
	first := true
	jw_byte(w, '{')
	jw_key(w, &first, "text")
	jw_str(w, button.text)
	if len(button.url) > 0 { jw_key(w, &first, "url"); jw_str(w, button.url) }
	if len(button.callback_data) > 0 { jw_key(w, &first, "callback_data"); jw_str(w, button.callback_data) }
	if len(button.switch_inline_query) > 0 {
		jw_key(w, &first, "switch_inline_query")
		jw_str(w, button.switch_inline_query)
	}
	if len(button.switch_inline_query_current_chat) > 0 {
		jw_key(w, &first, "switch_inline_query_current_chat")
		jw_str(w, button.switch_inline_query_current_chat)
	}
	jw_byte(w, '}')
}

// encode_inline_keyboard serializes markup as Telegram's reply_markup object.
@(private, require_results)
encode_inline_keyboard :: proc(markup: Inline_Keyboard_Markup, allocator := context.allocator) -> ([]u8, Error) {
	alloc := resolve_allocator(allocator)
	buf: [dynamic]u8
	buf.allocator = alloc
	w := Jw{buf = &buf}
	first := true
	jw_byte(&w, '{')
	jw_key(&w, &first, "inline_keyboard")
	jw_byte(&w, '[')
	for row, row_index in markup.rows {
		if row_index > 0 { jw_byte(&w, ',') }
		jw_byte(&w, '[')
		for button, button_index in row {
			if button_index > 0 { jw_byte(&w, ',') }
			write_keyboard_button(&w, button)
		}
		jw_byte(&w, ']')
	}
	jw_byte(&w, ']')
	jw_byte(&w, '}')
	return finish_encode(&buf, w.failed)
}

@(private)
write_reply_markup_field :: proc(w: ^Jw, first: ^bool, markup: Inline_Keyboard_Markup, allocator: runtime.Allocator) {
	if len(markup.rows) == 0 { return }
	raw, err := encode_inline_keyboard(markup, allocator)
	if err != .None { w.failed = true; return }
	defer free_bytes(raw, allocator)
	jw_key(w, first, "reply_markup")
	jw_put(w, string(raw))
}

@(private, require_results)
encode_send_message :: proc(
	chat_id: i64,
	text: string,
	reply_markup: Inline_Keyboard_Markup,
	allocator := context.allocator,
) -> ([]u8, Error) {
	if chat_id == 0 || len(text) == 0 { return nil, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	buf: [dynamic]u8
	buf.allocator = alloc
	w := Jw{buf = &buf}
	first := true
	jw_byte(&w, '{')
	jw_key(&w, &first, "chat_id"); jw_i64(&w, chat_id)
	jw_key(&w, &first, "text"); jw_str(&w, text)
	write_reply_markup_field(&w, &first, reply_markup, alloc)
	jw_byte(&w, '}')
	return finish_encode(&buf, w.failed)
}

@(private, require_results)
encode_edit_message_text :: proc(
	chat_id, message_id: i64,
	text: string,
	reply_markup: Inline_Keyboard_Markup,
	allocator := context.allocator,
) -> ([]u8, Error) {
	if chat_id == 0 || message_id <= 0 || len(text) == 0 { return nil, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	buf: [dynamic]u8
	buf.allocator = alloc
	w := Jw{buf = &buf}
	first := true
	jw_byte(&w, '{')
	jw_key(&w, &first, "chat_id"); jw_i64(&w, chat_id)
	jw_key(&w, &first, "message_id"); jw_i64(&w, message_id)
	jw_key(&w, &first, "text"); jw_str(&w, text)
	write_reply_markup_field(&w, &first, reply_markup, alloc)
	jw_byte(&w, '}')
	return finish_encode(&buf, w.failed)
}

@(private, require_results)
encode_delete_message :: proc(chat_id, message_id: i64, allocator := context.allocator) -> ([]u8, Error) {
	if chat_id == 0 || message_id <= 0 { return nil, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	buf: [dynamic]u8
	buf.allocator = alloc
	w := Jw{buf = &buf}
	first := true
	jw_byte(&w, '{')
	jw_key(&w, &first, "chat_id"); jw_i64(&w, chat_id)
	jw_key(&w, &first, "message_id"); jw_i64(&w, message_id)
	jw_byte(&w, '}')
	return finish_encode(&buf, w.failed)
}

@(private, require_results)
encode_answer_callback_query :: proc(
	callback_query_id: string,
	text: string,
	show_alert: bool,
	allocator := context.allocator,
) -> ([]u8, Error) {
	if len(callback_query_id) == 0 { return nil, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	buf: [dynamic]u8
	buf.allocator = alloc
	w := Jw{buf = &buf}
	first := true
	jw_byte(&w, '{')
	jw_key(&w, &first, "callback_query_id"); jw_str(&w, callback_query_id)
	if len(text) > 0 { jw_key(&w, &first, "text"); jw_str(&w, text) }
	if show_alert { jw_key(&w, &first, "show_alert"); jw_bool(&w, true) }
	jw_byte(&w, '}')
	return finish_encode(&buf, w.failed)
}

@(private, require_results)
encode_get_updates :: proc(
	offset: i64,
	timeout_sec, limit: int,
	allocator := context.allocator,
) -> ([]u8, Error) {
	if offset < 0 || timeout_sec < 0 || limit < 0 || limit > 100 { return nil, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	buf: [dynamic]u8
	buf.allocator = alloc
	w := Jw{buf = &buf}
	first := true
	jw_byte(&w, '{')
	if offset > 0 { jw_key(&w, &first, "offset"); jw_i64(&w, offset) }
	if timeout_sec > 0 { jw_key(&w, &first, "timeout"); jw_i64(&w, i64(timeout_sec)) }
	if limit > 0 { jw_key(&w, &first, "limit"); jw_i64(&w, i64(limit)) }
	jw_byte(&w, '}')
	return finish_encode(&buf, w.failed)
}

@(private, require_results)
encode_set_webhook :: proc(
	url: string,
	secret_token: string,
	drop_pending_updates: bool,
	allocator := context.allocator,
) -> ([]u8, Error) {
	if len(url) == 0 { return nil, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	buf: [dynamic]u8
	buf.allocator = alloc
	w := Jw{buf = &buf}
	first := true
	jw_byte(&w, '{')
	jw_key(&w, &first, "url"); jw_str(&w, url)
	if len(secret_token) > 0 { jw_key(&w, &first, "secret_token"); jw_str(&w, secret_token) }
	if drop_pending_updates { jw_key(&w, &first, "drop_pending_updates"); jw_bool(&w, true) }
	jw_byte(&w, '}')
	return finish_encode(&buf, w.failed)
}

@(private, require_results)
encode_delete_webhook :: proc(drop_pending_updates: bool, allocator := context.allocator) -> ([]u8, Error) {
	alloc := resolve_allocator(allocator)
	buf: [dynamic]u8
	buf.allocator = alloc
	w := Jw{buf = &buf}
	if drop_pending_updates {
		jw_put(&w, `{"drop_pending_updates":true}`)
	} else {
		jw_put(&w, `{}`)
	}
	return finish_encode(&buf, w.failed)
}

