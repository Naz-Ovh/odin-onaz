// Zero-DOM njson encoding and Cursor-based decoding for Discord REST payloads.
package discord

import "base:runtime"
import "core:strconv"
import "onaz:encoding/njson"
import "onaz:net/http"

@(private) resolve_allocator :: proc(allocator: runtime.Allocator) -> runtime.Allocator {
	if allocator.procedure == nil { return context.allocator }
	return allocator
}

@(private) map_njson_error :: proc(err: njson.Error) -> Error {
	if err.code == .None { return .None }
	if err.code == .No_Mem { return .Out_Of_Memory }
	return .Invalid_Json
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

@(private) dec_fail :: proc(dec: ^Dec, err: njson.Error) {
	if dec.err != .None || err.code == .None { return }
	dec.err = .Out_Of_Memory if err.code == .No_Mem else .Invalid_Json
}

@(private) dec_peek :: proc(dec: ^Dec) -> njson.Kind {
	if dec.err != .None { return .Null }
	kind, err := njson.cursor_peek_kind(&dec.c)
	if err.code != .None { dec_fail(dec, err); return .Null }
	return kind
}

@(private) dec_enter_object :: proc(dec: ^Dec) -> bool {
	if dec.err != .None { return false }
	if err := njson.cursor_enter_object(&dec.c); err.code != .None { dec_fail(dec, err); return false }
	return true
}

@(private) dec_enter_array :: proc(dec: ^Dec) -> bool {
	if dec.err != .None { return false }
	if err := njson.cursor_enter_array(&dec.c); err.code != .None { dec_fail(dec, err); return false }
	return true
}

@(private) dec_next_field :: proc(dec: ^Dec, first: ^bool) -> (key: string, has_more: bool) {
	if dec.err != .None { return "", false }
	k, has, err := njson.cursor_next_field(&dec.c, first, &dec.scratch)
	if err.code != .None { dec_fail(dec, err); return "", false }
	return k, has
}

@(private) dec_skip :: proc(dec: ^Dec) {
	if dec.err != .None { return }
	if err := njson.cursor_skip(&dec.c); err.code != .None { dec_fail(dec, err) }
}

@(private) dec_finish :: proc(dec: ^Dec) {
	if dec.err != .None { return }
	if err := njson.cursor_finish_trailing(&dec.c); err.code != .None { dec_fail(dec, err) }
}

@(private) dec_read_null :: proc(dec: ^Dec) {
	if dec.err != .None { return }
	if err := njson.cursor_read_null(&dec.c); err.code != .None { dec_fail(dec, err) }
}

@(private) dec_read_string_owned :: proc(dec: ^Dec) -> string {
	if dec.err != .None { return "" }
	kind := dec_peek(dec)
	if kind == .Null { dec_read_null(dec); return "" }
	if kind != .String { dec.err = .Invalid_Json; return "" }
	s, err := njson.cursor_read_string_alloc(&dec.c, dec.alloc, true)
	if err.code != .None { dec_fail(dec, err); return "" }
	return s
}

@(private) dec_read_i64 :: proc(dec: ^Dec) -> i64 {
	if dec.err != .None { return 0 }
	if dec_peek(dec) == .Null { dec_read_null(dec); return 0 }
	v, err := njson.cursor_read_i64(&dec.c)
	if err.code != .None { dec_fail(dec, err); return 0 }
	return v
}

@(private) dec_read_u64 :: proc(dec: ^Dec) -> u64 {
	if dec.err != .None { return 0 }
	if dec_peek(dec) == .Null { dec_read_null(dec); return 0 }
	v, err := njson.cursor_read_u64(&dec.c)
	if err.code != .None { dec_fail(dec, err); return 0 }
	return v
}

@(private) replace_owned_string :: proc(dst: ^string, value: string, allocator: runtime.Allocator) {
	if len(dst^) > 0 { free_string(dst^, allocator) }
	dst^ = value
}

// rate_limit_clone duplicates src including its bucket string.
@(require_results) rate_limit_clone :: proc(
	src: Rate_Limit,
	allocator := context.allocator,
) -> (Rate_Limit, Error) {
	alloc := resolve_allocator(allocator)
	out := src
	out.bucket = ""
	out.allocator = alloc
	if len(src.bucket) > 0 {
		cloned, err := make([]u8, len(src.bucket), alloc)
		if err != nil { return Rate_Limit{allocator = alloc}, .Out_Of_Memory }
		copy(cloned, src.bucket)
		out.bucket = string(cloned)
	}
	return out, .None
}

@(private) trim_ows :: proc(text: string) -> string {
	start := 0
	end := len(text)
	for start < end && (text[start] == ' ' || text[start] == '\t') { start += 1 }
	for end > start && (text[end - 1] == ' ' || text[end - 1] == '\t') { end -= 1 }
	return text[start:end]
}

@(private) header_lookup :: proc(headers: []http.Header, name: string) -> (value: string, ok: bool) {
	for h in headers {
		if http.eq_ignore_case(h.name, name) { return trim_ows(h.value), true }
	}
	return "", false
}

// parse_rate_limit_headers extracts Discord rate-limit metadata from response
// headers into a value owned by allocator.
@(require_results) parse_rate_limit_headers :: proc(
	headers: []http.Header,
	allocator := context.allocator,
) -> (Rate_Limit, Error) {
	alloc := resolve_allocator(allocator)
	out := Rate_Limit{allocator = alloc}
	if value, ok := header_lookup(headers, "X-RateLimit-Limit"); ok {
		v, vok := strconv.parse_int(value, 10)
		if vok { out.limit = v }
	}
	if value, ok := header_lookup(headers, "X-RateLimit-Remaining"); ok {
		v, vok := strconv.parse_int(value, 10)
		if vok { out.remaining = v }
	}
	if value, ok := header_lookup(headers, "X-RateLimit-Reset-After"); ok {
		v, vok := strconv.parse_f64(value)
		if vok { out.reset_after = v }
	}
	if value, ok := header_lookup(headers, "X-RateLimit-Global"); ok {
		out.global = http.eq_ignore_case(value, "true")
	}
	if value, ok := header_lookup(headers, "Retry-After"); ok {
		v, vok := strconv.parse_f64(value)
		if vok { out.retry_after = v }
	}
	if value, ok := header_lookup(headers, "X-RateLimit-Bucket"); ok && len(value) > 0 {
		cloned, err := make([]u8, len(value), alloc)
		if err != nil { return Rate_Limit{allocator = alloc}, .Out_Of_Memory }
		copy(cloned, value)
		out.bucket = string(cloned)
	}
	return out, .None
}

// Jw appends compact JSON bytes into a caller-owned dynamic buffer.
@(private) Jw :: struct {
	buf: [dynamic]u8,
	err: Error,
}

@(private) jw_init :: proc(w: ^Jw, allocator: runtime.Allocator) {
	w.buf.allocator = resolve_allocator(allocator)
	w.err = .None
}

@(private) jw_put :: proc(w: ^Jw, text: string) {
	if w.err != .None || len(text) == 0 { return }
	if _, err := append(&w.buf, ..transmute([]u8)text); err != nil { w.err = .Out_Of_Memory }
}

@(private) jw_byte :: proc(w: ^Jw, b: u8) {
	if w.err != .None { return }
	if _, err := append(&w.buf, b); err != nil { w.err = .Out_Of_Memory }
}

@(private) jw_string :: proc(w: ^Jw, text: string) {
	if w.err != .None { return }
	if njson.marshal_to_buffer(&w.buf, text, njson.MARSHAL_DEFAULT) != .None { w.err = .Out_Of_Memory }
}

@(private) jw_i64 :: proc(w: ^Jw, value: i64) {
	if w.err != .None { return }
	if njson.marshal_to_buffer(&w.buf, value, njson.MARSHAL_DEFAULT) != .None { w.err = .Out_Of_Memory }
}

@(private) jw_u64 :: proc(w: ^Jw, value: u64) {
	if w.err != .None { return }
	if njson.marshal_to_buffer(&w.buf, value, njson.MARSHAL_DEFAULT) != .None { w.err = .Out_Of_Memory }
}

@(private) jw_bool :: proc(w: ^Jw, value: bool) {
	jw_put(w, "true" if value else "false")
}

@(private) jw_key :: proc(w: ^Jw, first: ^bool, key: string) {
	if !first^ { jw_byte(w, ',') }
	first^ = false
	jw_string(w, key)
	jw_byte(w, ':')
}

@(private) json_raw_valid :: proc(text: string) -> bool {
	c := njson.cursor_init_string(text)
	if err := njson.cursor_skip(&c); err.code != .None { return false }
	return njson.cursor_finish_trailing(&c).code == .None
}

@(private) jw_raw_checked :: proc(w: ^Jw, text: string) {
	if w.err != .None || len(text) == 0 { return }
	if !json_raw_valid(text) { w.err = .Invalid_Json; return }
	jw_put(w, text)
}

@(private) write_embed :: proc(w: ^Jw, e: Embed) {
	jw_byte(w, '{')
	first := true
	if len(e.title) > 0 { jw_key(w, &first, "title"); jw_string(w, e.title) }
	if len(e.description) > 0 { jw_key(w, &first, "description"); jw_string(w, e.description) }
	if len(e.url) > 0 { jw_key(w, &first, "url"); jw_string(w, e.url) }
	if e.color != 0 { jw_key(w, &first, "color"); jw_i64(w, i64(e.color)) }
	if len(e.fields) > 0 {
		jw_key(w, &first, "fields")
		jw_byte(w, '[')
		for f, i in e.fields {
			if i > 0 { jw_byte(w, ',') }
			jw_byte(w, '{')
			ff := true
			jw_key(w, &ff, "name"); jw_string(w, f.name)
			jw_key(w, &ff, "value"); jw_string(w, f.value)
			if f.inline { jw_key(w, &ff, "inline"); jw_bool(w, true) }
			jw_byte(w, '}')
		}
		jw_byte(w, ']')
	}
	if len(e.footer_text) > 0 || len(e.footer_icon_url) > 0 {
		jw_key(w, &first, "footer")
		jw_byte(w, '{')
		ff := true
		if len(e.footer_text) > 0 { jw_key(w, &ff, "text"); jw_string(w, e.footer_text) }
		if len(e.footer_icon_url) > 0 { jw_key(w, &ff, "icon_url"); jw_string(w, e.footer_icon_url) }
		jw_byte(w, '}')
	}
	if len(e.image_url) > 0 {
		jw_key(w, &first, "image"); jw_put(w, `{"url":`); jw_string(w, e.image_url); jw_byte(w, '}')
	}
	if len(e.thumbnail_url) > 0 {
		jw_key(w, &first, "thumbnail"); jw_put(w, `{"url":`); jw_string(w, e.thumbnail_url); jw_byte(w, '}')
	}
	if len(e.author_name) > 0 || len(e.author_icon_url) > 0 {
		jw_key(w, &first, "author")
		jw_byte(w, '{')
		af := true
		if len(e.author_name) > 0 { jw_key(w, &af, "name"); jw_string(w, e.author_name) }
		if len(e.author_url) > 0 { jw_key(w, &af, "url"); jw_string(w, e.author_url) }
		if len(e.author_icon_url) > 0 { jw_key(w, &af, "icon_url"); jw_string(w, e.author_icon_url) }
		jw_byte(w, '}')
	}
	if len(e.timestamp) > 0 { jw_key(w, &first, "timestamp"); jw_string(w, e.timestamp) }
	jw_byte(w, '}')
}

@(private) write_message_params :: proc(w: ^Jw, p: Message_Params) {
	jw_byte(w, '{')
	first := true
	if len(p.content) > 0 { jw_key(w, &first, "content"); jw_string(w, p.content) }
	if len(p.embeds) > 0 {
		jw_key(w, &first, "embeds")
		jw_byte(w, '[')
		for e, i in p.embeds {
			if i > 0 { jw_byte(w, ',') }
			write_embed(w, e)
		}
		jw_byte(w, ']')
	}
	if p.tts { jw_key(w, &first, "tts"); jw_bool(w, true) }
	if len(p.username) > 0 { jw_key(w, &first, "username"); jw_string(w, p.username) }
	if len(p.avatar_url) > 0 { jw_key(w, &first, "avatar_url"); jw_string(w, p.avatar_url) }
	if len(p.thread_name) > 0 { jw_key(w, &first, "thread_name"); jw_string(w, p.thread_name) }
	if p.flags != 0 { jw_key(w, &first, "flags"); jw_u64(w, p.flags) }
	jw_byte(w, '}')
}

// encode_message_params serializes Message_Params into owned JSON bytes.
@(require_results) encode_message_params :: proc(
	params: Message_Params,
	allocator := context.allocator,
) -> ([]u8, Error) {
	w: Jw
	jw_init(&w, allocator)
	write_message_params(&w, params)
	if w.err != .None { delete(w.buf); return nil, w.err }
	return w.buf[:], .None
}

// encode_slash_command serializes a global application command request body.
@(require_results) encode_slash_command :: proc(
	cmd: Slash_Command,
	allocator := context.allocator,
) -> ([]u8, Error) {
	if len(cmd.name) == 0 || len(cmd.description) == 0 { return nil, .Invalid_Argument }
	w: Jw
	jw_init(&w, allocator)
	jw_byte(&w, '{')
	first := true
	jw_key(&w, &first, "name"); jw_string(&w, cmd.name)
	jw_key(&w, &first, "description"); jw_string(&w, cmd.description)
	if cmd.type != 0 { jw_key(&w, &first, "type"); jw_i64(&w, i64(cmd.type)) }
	if len(cmd.options_json) > 0 { jw_key(&w, &first, "options"); jw_raw_checked(&w, cmd.options_json) }
	jw_byte(&w, '}')
	if w.err != .None { delete(w.buf); return nil, w.err }
	return w.buf[:], .None
}

@(private) parse_author :: proc(dec: ^Dec, msg: ^Message) {
	kind := dec_peek(dec)
	if kind == .Null { dec_read_null(dec); return }
	if kind != .Object || !dec_enter_object(dec) {
		if dec.err == .None { dec.err = .Invalid_Json }
		return
	}
	first := true
	for {
		key, more := dec_next_field(dec, &first)
		if !more { break }
		switch key {
		case "id": replace_owned_string(&msg.author_id, dec_read_string_owned(dec), dec.alloc)
		case "username": replace_owned_string(&msg.author_name, dec_read_string_owned(dec), dec.alloc)
		case: dec_skip(dec)
		}
		if dec.err != .None { break }
	}
}

// decode_message decodes a Discord message JSON object with njson.Cursor.
@(require_results) decode_message :: proc(data: []u8, allocator := context.allocator) -> (Message, Error) {
	alloc := resolve_allocator(allocator)
	dec: Dec
	dec_init(&dec, data, alloc)
	defer dec_destroy(&dec)
	msg := Message{allocator = alloc}
	ok := false
	defer if !ok { message_destroy(&msg) }
	if !dec_enter_object(&dec) { return {}, dec.err }
	first := true
	for {
		key, more := dec_next_field(&dec, &first)
		if !more { break }
		switch key {
		case "id": replace_owned_string(&msg.id, dec_read_string_owned(&dec), alloc)
		case "channel_id": replace_owned_string(&msg.channel_id, dec_read_string_owned(&dec), alloc)
		case "guild_id": replace_owned_string(&msg.guild_id, dec_read_string_owned(&dec), alloc)
		case "content": replace_owned_string(&msg.content, dec_read_string_owned(&dec), alloc)
		case "timestamp": replace_owned_string(&msg.timestamp, dec_read_string_owned(&dec), alloc)
		case "edited_timestamp": replace_owned_string(&msg.edited_timestamp, dec_read_string_owned(&dec), alloc)
		case "webhook_id": replace_owned_string(&msg.webhook_id, dec_read_string_owned(&dec), alloc)
		case "author": parse_author(&dec, &msg)
		case "type": msg.type = int(dec_read_i64(&dec))
		case "flags": msg.flags = dec_read_u64(&dec)
		case: dec_skip(&dec)
		}
		if dec.err != .None { return {}, dec.err }
	}
	dec_finish(&dec)
	if dec.err != .None { return {}, dec.err }
	ok = true
	return msg, .None
}

// decode_channel decodes a Discord channel JSON object with njson.Cursor.
@(require_results) decode_channel :: proc(data: []u8, allocator := context.allocator) -> (Channel, Error) {
	alloc := resolve_allocator(allocator)
	dec: Dec
	dec_init(&dec, data, alloc)
	defer dec_destroy(&dec)
	ch := Channel{allocator = alloc}
	ok := false
	defer if !ok { channel_destroy(&ch) }
	if !dec_enter_object(&dec) { return {}, dec.err }
	first := true
	for {
		key, more := dec_next_field(&dec, &first)
		if !more { break }
		switch key {
		case "id": replace_owned_string(&ch.id, dec_read_string_owned(&dec), alloc)
		case "name": replace_owned_string(&ch.name, dec_read_string_owned(&dec), alloc)
		case "guild_id": replace_owned_string(&ch.guild_id, dec_read_string_owned(&dec), alloc)
		case "topic": replace_owned_string(&ch.topic, dec_read_string_owned(&dec), alloc)
		case "owner_id": replace_owned_string(&ch.owner_id, dec_read_string_owned(&dec), alloc)
		case "last_message_id": replace_owned_string(&ch.last_message_id, dec_read_string_owned(&dec), alloc)
		case "type": ch.type = int(dec_read_i64(&dec))
		case "position": ch.position = int(dec_read_i64(&dec))
		case "nsfw":
			if dec_peek(&dec) == .Bool {
				v, err := njson.cursor_read_bool(&dec.c)
				if err.code != .None { dec_fail(&dec, err) } else { ch.nsfw = v }
			} else { dec_skip(&dec) }
		case: dec_skip(&dec)
		}
		if dec.err != .None { return {}, dec.err }
	}
	dec_finish(&dec)
	if dec.err != .None { return {}, dec.err }
	ok = true
	return ch, .None
}

// decode_slash_command decodes a registered command response object.
@(require_results) decode_slash_command :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (Slash_Command, Error) {
	alloc := resolve_allocator(allocator)
	dec: Dec
	dec_init(&dec, data, alloc)
	defer dec_destroy(&dec)
	cmd := Slash_Command{allocator = alloc}
	ok := false
	defer if !ok { slash_command_destroy(&cmd) }
	if !dec_enter_object(&dec) { return {}, dec.err }
	first := true
	for {
		key, more := dec_next_field(&dec, &first)
		if !more { break }
		switch key {
		case "id": replace_owned_string(&cmd.id, dec_read_string_owned(&dec), alloc)
		case "application_id": replace_owned_string(&cmd.application_id, dec_read_string_owned(&dec), alloc)
		case "version": replace_owned_string(&cmd.version, dec_read_string_owned(&dec), alloc)
		case "name": replace_owned_string(&cmd.name, dec_read_string_owned(&dec), alloc)
		case "description": replace_owned_string(&cmd.description, dec_read_string_owned(&dec), alloc)
		case "type": cmd.type = int(dec_read_i64(&dec))
		case: dec_skip(&dec)
		}
		if dec.err != .None { return {}, dec.err }
	}
	dec_finish(&dec)
	if dec.err != .None { return {}, dec.err }
	ok = true
	return cmd, .None
}

// decode_api_error parses Discord's error envelope best-effort and clones rate.
@(require_results) decode_api_error :: proc(
	body: []u8,
	status: u16,
	rate: Rate_Limit,
	allocator := context.allocator,
) -> (Api_Error_Info, Error) {
	alloc := resolve_allocator(allocator)
	rate_copy, rerr := rate_limit_clone(rate, alloc)
	if rerr != .None { return {}, rerr }
	info := Api_Error_Info{status = status, rate_limit = rate_copy, allocator = alloc}
	if len(body) == 0 { return info, .None }
	dec: Dec
	dec_init(&dec, body, alloc)
	defer dec_destroy(&dec)
	message := ""
	if !dec_enter_object(&dec) { return info, .None }
	first := true
	for {
		key, more := dec_next_field(&dec, &first)
		if !more { break }
		switch key {
		case "message": replace_owned_string(&message, dec_read_string_owned(&dec), alloc)
		case "code": info.code = int(dec_read_i64(&dec))
		case: dec_skip(&dec)
		}
		if dec.err != .None { break }
	}
	if dec.err == .None { dec_finish(&dec) }
	if dec.err != .None {
		if len(message) > 0 { free_string(message, alloc) }
		return info, .None
	}
	info.message = message
	return info, .None
}
