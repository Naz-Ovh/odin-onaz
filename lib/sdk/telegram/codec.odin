// Zero-DOM njson response/update decoding and constant-time webhook secret
// verification for onaz:sdk/telegram.
package telegram

import "base:runtime"
import "core:crypto"
import "onaz:encoding/njson"

// verify_webhook_secret compares X-Telegram-Bot-Api-Secret-Token in constant
// time with zero allocations; an empty expected secret never matches.
@(require_results)
verify_webhook_secret :: proc(expected, header_value: string) -> bool {
	if len(expected) == 0 { return false }
	return crypto.compare_constant_time(transmute([]byte)expected, transmute([]byte)header_value) == 1
}

@(private) Dec :: struct {
	c:       njson.Cursor,
	scratch: [dynamic]u8,
	alloc:   runtime.Allocator,
	err:     Error,
}

@(private) dec_init :: proc(dec: ^Dec, src: []u8, allocator: runtime.Allocator) {
	dec^ = Dec{c = njson.cursor_init(src), alloc = resolve_allocator(allocator)}
	dec.scratch.allocator = dec.alloc
}

@(private) dec_destroy :: proc(dec: ^Dec) {
	if raw_data(dec.scratch) != nil { delete(dec.scratch) }
}

@(private) dec_fail :: proc(dec: ^Dec, e: njson.Error) {
	if dec.err != .None || e.code == .None { return }
	dec.err = .Out_Of_Memory if e.code == .No_Mem else .Invalid_Json
}

@(private) dec_peek :: proc(dec: ^Dec) -> njson.Kind {
	if dec.err != .None { return .Null }
	kind, e := njson.cursor_peek_kind(&dec.c)
	if e.code != .None { dec_fail(dec, e); return .Null }
	return kind
}

@(private) dec_enter_object :: proc(dec: ^Dec) -> bool {
	if dec.err != .None { return false }
	if e := njson.cursor_enter_object(&dec.c); e.code != .None { dec_fail(dec, e); return false }
	return true
}

@(private) dec_enter_array :: proc(dec: ^Dec) -> bool {
	if dec.err != .None { return false }
	if e := njson.cursor_enter_array(&dec.c); e.code != .None { dec_fail(dec, e); return false }
	return true
}

@(private) dec_next_field :: proc(dec: ^Dec, first: ^bool) -> (key: string, has_more: bool) {
	if dec.err != .None { return "", false }
	k, more, e := njson.cursor_next_field(&dec.c, first, &dec.scratch)
	if e.code != .None { dec_fail(dec, e); return "", false }
	return k, more
}

@(private) dec_next_elem :: proc(dec: ^Dec, first: ^bool) -> (has_more: bool) {
	if dec.err != .None { return false }
	more, e := njson.cursor_next_elem(&dec.c, first)
	if e.code != .None { dec_fail(dec, e); return false }
	return more
}

@(private) dec_read_null :: proc(dec: ^Dec) {
	if dec.err != .None { return }
	if e := njson.cursor_read_null(&dec.c); e.code != .None { dec_fail(dec, e) }
}

@(private) dec_skip :: proc(dec: ^Dec) {
	if dec.err != .None { return }
	if e := njson.cursor_skip(&dec.c); e.code != .None { dec_fail(dec, e) }
}

@(private) dec_finish :: proc(dec: ^Dec) {
	if dec.err != .None { return }
	if e := njson.cursor_finish_trailing(&dec.c); e.code != .None { dec_fail(dec, e) }
}

@(private) dec_read_string_owned :: proc(dec: ^Dec) -> string {
	if dec.err != .None { return "" }
	kind := dec_peek(dec)
	if dec.err != .None { return "" }
	if kind == .Null { dec_read_null(dec); return "" }
	if kind != .String { dec.err = .Invalid_Json; return "" }
	s, e := njson.cursor_read_string_alloc(&dec.c, dec.alloc, true)
	if e.code != .None { dec_fail(dec, e); return "" }
	return s
}

@(private) dec_read_i64 :: proc(dec: ^Dec) -> i64 {
	if dec.err != .None { return 0 }
	kind := dec_peek(dec)
	if dec.err != .None { return 0 }
	if kind == .Null { dec_read_null(dec); return 0 }
	v, e := njson.cursor_read_i64(&dec.c)
	if e.code != .None { dec_fail(dec, e); return 0 }
	return v
}

@(private) dec_read_int :: proc(dec: ^Dec) -> int {
	v := dec_read_i64(dec)
	if dec.err != .None { return 0 }
	if v < i64(min(int)) || v > i64(max(int)) { dec.err = .Invalid_Json; return 0 }
	return int(v)
}

@(private) dec_read_bool :: proc(dec: ^Dec) -> bool {
	if dec.err != .None { return false }
	kind := dec_peek(dec)
	if dec.err != .None { return false }
	if kind == .Null { dec_read_null(dec); return false }
	v, e := njson.cursor_read_bool(&dec.c)
	if e.code != .None { dec_fail(dec, e); return false }
	return v
}

@(private) dec_read_object_field :: proc(dec: ^Dec) -> (is_object: bool, is_null: bool) {
	kind := dec_peek(dec)
	if dec.err != .None { return false, false }
	if kind == .Null { dec_read_null(dec); return false, true }
	if kind != .Object { dec.err = .Invalid_Json; return false, false }
	return true, false
}

@(private, require_results)
parse_user_value :: proc(dec: ^Dec) -> (user: User, ok: bool) {
	user.allocator = dec.alloc
	success := false
	defer if !success { user_destroy(&user) }
	if !dec_enter_object(dec) { return {}, false }
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "id": user.id = dec_read_i64(dec)
		case "is_bot": user.is_bot = dec_read_bool(dec)
		case "first_name": replace_owned_string(&user.first_name, dec_read_string_owned(dec), dec.alloc)
		case "last_name": replace_owned_string(&user.last_name, dec_read_string_owned(dec), dec.alloc)
		case "username": replace_owned_string(&user.username, dec_read_string_owned(dec), dec.alloc)
		case "language_code": replace_owned_string(&user.language_code, dec_read_string_owned(dec), dec.alloc)
		case: dec_skip(dec)
		}
		if dec.err != .None { return {}, false }
	}
	success = true
	return user, true
}

@(private, require_results)
parse_chat_value :: proc(dec: ^Dec) -> (chat: Chat, ok: bool) {
	chat.allocator = dec.alloc
	success := false
	defer if !success { chat_destroy(&chat) }
	if !dec_enter_object(dec) { return {}, false }
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "id": chat.id = dec_read_i64(dec)
		case "type": replace_owned_string(&chat.type, dec_read_string_owned(dec), dec.alloc)
		case "title": replace_owned_string(&chat.title, dec_read_string_owned(dec), dec.alloc)
		case "username": replace_owned_string(&chat.username, dec_read_string_owned(dec), dec.alloc)
		case "first_name": replace_owned_string(&chat.first_name, dec_read_string_owned(dec), dec.alloc)
		case "last_name": replace_owned_string(&chat.last_name, dec_read_string_owned(dec), dec.alloc)
		case: dec_skip(dec)
		}
		if dec.err != .None { return {}, false }
	}
	success = true
	return chat, true
}

@(private, require_results)
parse_message_value :: proc(dec: ^Dec) -> (message: Message, ok: bool) {
	message.allocator = dec.alloc
	success := false
	defer if !success { message_destroy(&message) }
	if !dec_enter_object(dec) { return {}, false }
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "message_id": message.message_id = dec_read_i64(dec)
		case "date": message.date = dec_read_i64(dec)
		case "text": replace_owned_string(&message.text, dec_read_string_owned(dec), dec.alloc)
		case "caption": replace_owned_string(&message.caption, dec_read_string_owned(dec), dec.alloc)
		case "from":
			is_object, is_null := dec_read_object_field(dec)
			if is_object {
				parsed, pok := parse_user_value(dec)
				if !pok { return {}, false }
				user_destroy(&message.from)
				message.from = parsed
			} else if is_null {
				user_destroy(&message.from)
				message.from = User{allocator = dec.alloc}
			}
		case "chat":
			is_object, is_null := dec_read_object_field(dec)
			if is_object {
				parsed, cok := parse_chat_value(dec)
				if !cok { return {}, false }
				chat_destroy(&message.chat)
				message.chat = parsed
			} else if is_null {
				chat_destroy(&message.chat)
				message.chat = Chat{allocator = dec.alloc}
			}
		case: dec_skip(dec)
		}
		if dec.err != .None { return {}, false }
	}
	success = true
	return message, true
}

@(private, require_results)
parse_callback_query_value :: proc(dec: ^Dec) -> (query: Callback_Query, ok: bool) {
	query.allocator = dec.alloc
	success := false
	defer if !success { callback_query_destroy(&query) }
	if !dec_enter_object(dec) { return {}, false }
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "id": replace_owned_string(&query.id, dec_read_string_owned(dec), dec.alloc)
		case "chat_instance": replace_owned_string(&query.chat_instance, dec_read_string_owned(dec), dec.alloc)
		case "data": replace_owned_string(&query.data, dec_read_string_owned(dec), dec.alloc)
		case "from":
			is_object, is_null := dec_read_object_field(dec)
			if is_object {
				parsed, pok := parse_user_value(dec)
				if !pok { return {}, false }
				user_destroy(&query.from)
				query.from = parsed
			} else if is_null {
				user_destroy(&query.from)
				query.from = User{allocator = dec.alloc}
			}
		case "message":
			is_object, is_null := dec_read_object_field(dec)
			if is_object {
				parsed, mok := parse_message_value(dec)
				if !mok { return {}, false }
				message_destroy(&query.message)
				query.message = parsed
				query.has_message = true
			} else if is_null {
				message_destroy(&query.message)
				query.message = Message{allocator = dec.alloc}
				query.has_message = false
			}
		case: dec_skip(dec)
		}
		if dec.err != .None { return {}, false }
	}
	success = true
	return query, true
}

@(private, require_results)
parse_update_value :: proc(dec: ^Dec) -> (update: Update, ok: bool) {
	update.allocator = dec.alloc
	success := false
	defer if !success { update_destroy(&update) }
	if !dec_enter_object(dec) { return {}, false }
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "update_id": update.update_id = dec_read_i64(dec)
		case "message":
			is_object, is_null := dec_read_object_field(dec)
			if is_object {
				parsed, mok := parse_message_value(dec)
				if !mok { return {}, false }
				message_destroy(&update.message)
				update.message = parsed
				update.has_message = true
			} else if is_null {
				message_destroy(&update.message)
				update.message = Message{allocator = dec.alloc}
				update.has_message = false
			}
		case "edited_message":
			is_object, is_null := dec_read_object_field(dec)
			if is_object {
				parsed, mok := parse_message_value(dec)
				if !mok { return {}, false }
				message_destroy(&update.edited_message)
				update.edited_message = parsed
				update.has_edited_message = true
			} else if is_null {
				message_destroy(&update.edited_message)
				update.edited_message = Message{allocator = dec.alloc}
				update.has_edited_message = false
			}
		case "callback_query":
			is_object, is_null := dec_read_object_field(dec)
			if is_object {
				parsed, cok := parse_callback_query_value(dec)
				if !cok { return {}, false }
				callback_query_destroy(&update.callback_query)
				update.callback_query = parsed
				update.has_callback_query = true
			} else if is_null {
				callback_query_destroy(&update.callback_query)
				update.callback_query = Callback_Query{allocator = dec.alloc}
				update.has_callback_query = false
			}
		case: dec_skip(dec)
		}
		if dec.err != .None { return {}, false }
	}
	success = true
	return update, true
}

// parse_update decodes one Update JSON object into owned strings.
@(require_results)
parse_update :: proc(data: []u8, allocator := context.allocator) -> (update: Update, err: Error) {
	dec: Dec
	dec_init(&dec, data, allocator)
	defer dec_destroy(&dec)
	parsed, ok := parse_update_value(&dec)
	if !ok { return {}, dec.err }
	dec_finish(&dec)
	if dec.err != .None { update_destroy(&parsed); return {}, dec.err }
	return parsed, .None
}

@(private, require_results)
decode_user_result :: proc(data: []u8, allocator: runtime.Allocator) -> (User, Error) {
	dec: Dec
	dec_init(&dec, data, allocator)
	defer dec_destroy(&dec)
	user, ok := parse_user_value(&dec)
	if !ok { return {}, dec.err }
	dec_finish(&dec)
	if dec.err != .None { user_destroy(&user); return {}, dec.err }
	return user, .None
}

@(private, require_results)
decode_message_result :: proc(data: []u8, allocator: runtime.Allocator) -> (Message, Error) {
	dec: Dec
	dec_init(&dec, data, allocator)
	defer dec_destroy(&dec)
	message, ok := parse_message_value(&dec)
	if !ok { return {}, dec.err }
	dec_finish(&dec)
	if dec.err != .None { message_destroy(&message); return {}, dec.err }
	return message, .None
}

@(private, require_results)
decode_bool_result :: proc(data: []u8, allocator: runtime.Allocator) -> (bool, Error) {
	dec: Dec
	dec_init(&dec, data, allocator)
	defer dec_destroy(&dec)
	value := dec_read_bool(&dec)
	if dec.err != .None { return false, dec.err }
	dec_finish(&dec)
	if dec.err != .None { return false, dec.err }
	return value, .None
}

@(private, require_results)
parse_updates_result :: proc(data: []u8, allocator: runtime.Allocator) -> ([]Update, Error) {
	dec: Dec
	dec_init(&dec, data, allocator)
	defer dec_destroy(&dec)
	if !dec_enter_array(&dec) {
		if dec.err == .None { dec.err = .Invalid_Json }
		return nil, dec.err
	}
	items: [dynamic]Update
	items.allocator = dec.alloc
	owned := false
	defer if !owned {
		for &item in items { update_destroy(&item) }
		delete(items)
	}
	first := true
	for {
		has_more := dec_next_elem(&dec, &first)
		if dec.err != .None { return nil, dec.err }
		if !has_more { break }
		parsed_update, ok := parse_update_value(&dec)
		if !ok { return nil, dec.err }
		if _, aerr := append(&items, parsed_update); aerr != nil {
			update_destroy(&parsed_update)
			return nil, .Out_Of_Memory
		}
	}
	dec_finish(&dec)
	if dec.err != .None { return nil, dec.err }
	if len(items) == 0 { delete(items); owned = true; return nil, .None }
	owned = true
	return items[:], .None
}

@(private) Envelope :: struct {
	ok:          bool,
	error_code:  int,
	result_json: []u8,
	has_result:  bool,
}

@(private, require_results)
parse_envelope :: proc(data: []u8, allocator: runtime.Allocator) -> (env: Envelope, info: Api_Error_Info, err: Error) {
	alloc := resolve_allocator(allocator)
	info = Api_Error_Info{allocator = alloc}
	dec: Dec
	dec_init(&dec, data, alloc)
	defer dec_destroy(&dec)
	if !dec_enter_object(&dec) {
		if dec.err == .None { dec.err = .Invalid_Json }
		return {}, info, dec.err
	}
	has_ok := false
	ok_value := false
	first := true
	for {
		key, has_more := dec_next_field(&dec, &first)
		if !has_more { break }
		switch key {
		case "ok": has_ok = true; ok_value = dec_read_bool(&dec)
		case "result":
			start := dec.c.pos
			if serr := njson.cursor_skip(&dec.c); serr.code != .None {
				dec_fail(&dec, serr)
			} else {
				env.result_json = data[start:dec.c.pos]
				env.has_result = true
			}
		case "error_code":
			env.error_code = dec_read_int(&dec)
			info.error_code = env.error_code
		case "description":
			replace_owned_string(&info.description, dec_read_string_owned(&dec), alloc)
		case "parameters":
			kind := dec_peek(&dec)
			if dec.err != .None { break }
			if kind == .Null {
				dec_read_null(&dec)
			} else if kind == .Object {
				if !dec_enter_object(&dec) { break }
				pfirst := true
				for {
					pkey, pmore := dec_next_field(&dec, &pfirst)
					if !pmore { break }
					if pkey == "retry_after" {
						info.retry_after = dec_read_int(&dec)
					} else {
						dec_skip(&dec)
					}
					if dec.err != .None { break }
				}
			} else {
				dec.err = .Invalid_Json
			}
		case: dec_skip(&dec)
		}
		if dec.err != .None { break }
	}
	if dec.err == .None && !has_ok { dec.err = .Invalid_Json }
	if dec.err == .None { dec_finish(&dec) }
	if dec.err != .None {
		free_string(info.description, alloc)
		info.description = ""
		return {}, info, dec.err
	}
	env.ok = ok_value
	env.error_code = info.error_code
	return env, info, .None
}

// parse_updates_response decodes a full getUpdates envelope, including
// Telegram error payloads with parameters.retry_after.
@(require_results)
parse_updates_response :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	updates: []Update,
	api_err: Api_Error_Info,
	err: Error,
) {
	alloc := resolve_allocator(allocator)
	env, info, eerr := parse_envelope(data, alloc)
	if eerr != .None { return nil, info, eerr }
	info.http_status = 0
	if !env.ok {
		if info.error_code > 0 && info.error_code <= 65535 { info.http_status = u16(info.error_code) }
		return nil, info, .Api_Error
	}
	if !env.has_result {
		api_error_destroy(&info)
		return nil, Api_Error_Info{allocator = alloc}, .Invalid_Json
	}
	free_string(info.description, alloc)
	info.description = ""
	parsed_updates, uerr := parse_updates_result(env.result_json, alloc)
	if uerr != .None {
		api_error_destroy(&info)
		return nil, Api_Error_Info{allocator = alloc}, uerr
	}
	return parsed_updates, info, .None
}
