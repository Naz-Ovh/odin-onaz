// Sans-I/O SSE payload decoding over njson.Cursor and the blocking stream driver.
package anthropic
import "base:runtime"
import "onaz:encoding/njson"
import "onaz:net/http"
import "onaz:net/sse"
@(private) Dec :: struct {
	c:       njson.Cursor,
	scratch: [dynamic]u8,
	alloc:   runtime.Allocator,
	err:     Error,
}
@(private) dec_init :: proc(dec: ^Dec, src: []u8, allocator: runtime.Allocator) {
	dec^ = Dec{
		c     = njson.cursor_init(src),
		alloc = resolve_allocator(allocator),
	}
	dec.scratch.allocator = dec.alloc
}
@(private) dec_destroy :: proc(dec: ^Dec) {
	if raw_data(dec.scratch) != nil { delete(dec.scratch) }
}
@(private) dec_fail :: proc(dec: ^Dec, err: njson.Error) {
	if dec.err != .None || err.code == .None { return }
	if err.code == .No_Mem {
		dec.err = .Out_Of_Memory
	} else {
		dec.err = .Invalid_Json
	}
}
@(private, require_results) dec_peek :: proc(dec: ^Dec) -> njson.Kind {
	if dec.err != .None { return .Null }
	kind, err := njson.cursor_peek_kind(&dec.c)
	if err.code != .None {
		dec_fail(dec, err)
		return .Null
	}
	return kind
}
@(private, require_results) dec_enter_object :: proc(dec: ^Dec) -> bool {
	if dec.err != .None { return false }
	if err := njson.cursor_enter_object(&dec.c); err.code != .None {
		dec_fail(dec, err)
		return false
	}
	return true
}
@(private, require_results) dec_enter_array :: proc(dec: ^Dec) -> bool {
	if dec.err != .None { return false }
	if err := njson.cursor_enter_array(&dec.c); err.code != .None {
		dec_fail(dec, err)
		return false
	}
	return true
}
@(private, require_results) dec_next_field :: proc(dec: ^Dec, first: ^bool) -> (key: string, has_more: bool) {
	if dec.err != .None { return "", false }
	k, more, err := njson.cursor_next_field(&dec.c, first, &dec.scratch)
	if err.code != .None {
		dec_fail(dec, err)
		return "", false
	}
	return k, more
}
@(private, require_results) dec_next_elem :: proc(dec: ^Dec, first: ^bool) -> bool {
	if dec.err != .None { return false }
	more, err := njson.cursor_next_elem(&dec.c, first)
	if err.code != .None {
		dec_fail(dec, err)
		return false
	}
	return more
}
@(private) dec_read_null :: proc(dec: ^Dec) {
	if dec.err != .None { return }
	if err := njson.cursor_read_null(&dec.c); err.code != .None { dec_fail(dec, err) }
}
@(private) dec_skip :: proc(dec: ^Dec) {
	if dec.err != .None { return }
	if err := njson.cursor_skip(&dec.c); err.code != .None { dec_fail(dec, err) }
}
@(private) dec_finish :: proc(dec: ^Dec) {
	if dec.err != .None { return }
	if err := njson.cursor_finish_trailing(&dec.c); err.code != .None { dec_fail(dec, err) }
}
@(private, require_results) dec_read_string_owned :: proc(dec: ^Dec) -> string {
	if dec.err != .None { return "" }
	kind := dec_peek(dec)
	if dec.err != .None { return "" }
	if kind == .Null {
		dec_read_null(dec)
		return ""
	}
	if kind != .String {
		dec.err = .Invalid_Json
		return ""
	}
	s, err := njson.cursor_read_string_alloc(&dec.c, dec.alloc, true)
	if err.code != .None {
		dec_fail(dec, err)
		return ""
	}
	return s
}
@(private, require_results) dec_read_string_transient :: proc(dec: ^Dec) -> string {
	if dec.err != .None { return "" }
	kind := dec_peek(dec)
	if dec.err != .None { return "" }
	if kind == .Null {
		dec_read_null(dec)
		return ""
	}
	if kind != .String {
		dec.err = .Invalid_Json
		return ""
	}
	s, _, err := njson.cursor_read_string(&dec.c, &dec.scratch)
	if err.code != .None {
		dec_fail(dec, err)
		return ""
	}
	return s
}
@(private, require_results) dec_read_i64 :: proc(dec: ^Dec) -> i64 {
	if dec.err != .None { return 0 }
	kind := dec_peek(dec)
	if dec.err != .None { return 0 }
	if kind == .Null {
		dec_read_null(dec)
		return 0
	}
	v, err := njson.cursor_read_i64(&dec.c)
	if err.code != .None {
		dec_fail(dec, err)
		return 0
	}
	return v
}
@(private, require_results) dec_read_bool :: proc(dec: ^Dec) -> bool {
	if dec.err != .None { return false }
	kind := dec_peek(dec)
	if dec.err != .None { return false }
	if kind == .Null {
		dec_read_null(dec)
		return false
	}
	v, err := njson.cursor_read_bool(&dec.c)
	if err.code != .None {
		dec_fail(dec, err)
		return false
	}
	return v
}
@(private, require_results) dec_read_raw_owned :: proc(dec: ^Dec) -> string {
	if dec.err != .None { return "" }
	kind := dec_peek(dec)
	if dec.err != .None { return "" }
	if kind == .Null {
		dec_read_null(dec)
		return ""
	}
	raw, err := njson.cursor_read_raw(&dec.c)
	if err.code != .None {
		dec_fail(dec, err)
		return ""
	}
	owned, oerr := clone_owned_string(string(raw), dec.alloc)
	if oerr != .None {
		dec.err = .Out_Of_Memory
		return ""
	}
	return owned
}
@(private, require_results) parse_content_blocks_array :: proc(dec: ^Dec) -> (blocks: []Content_Block, ok: bool) {
	list: [dynamic]Content_Block
	list.allocator = dec.alloc
	success := false
	defer if !success {
		for i in 0 ..< len(list) { content_block_destroy(&list[i], dec.alloc) }
		if raw_data(list) != nil { runtime.delete(list[:], dec.alloc) }
	}
	first := true
	for {
		if !dec_next_elem(dec, &first) { break }
		block, bok := parse_content_block_object(dec)
		if !bok { return nil, false }
		if _, aerr := append(&list, block); aerr != nil {
			content_block_destroy(&block, dec.alloc)
			dec.err = .Out_Of_Memory
			return nil, false
		}
	}
	if dec.err != .None { return nil, false }
	success = true
	return list[:], true
}
@(private, require_results) parse_content_block_object :: proc(dec: ^Dec) -> (block: Content_Block, ok: bool) {
	if !dec_enter_object(dec) {
		return {}, false
	}
	success := false
	defer if !success {
		content_block_destroy(&block, dec.alloc)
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
			replace_owned_string(&block.type, dec_read_string_owned(dec), dec.alloc)
		case "text":
			replace_owned_string(&block.text, dec_read_string_owned(dec), dec.alloc)
		case "id":
			replace_owned_string(&block.id, dec_read_string_owned(dec), dec.alloc)
		case "name":
			replace_owned_string(&block.name, dec_read_string_owned(dec), dec.alloc)
		case "thinking":
			replace_owned_string(&block.thinking, dec_read_string_owned(dec), dec.alloc)
		case "signature":
			replace_owned_string(&block.signature, dec_read_string_owned(dec), dec.alloc)
		case "tool_use_id":
			replace_owned_string(&block.tool_use_id, dec_read_string_owned(dec), dec.alloc)
		case "data":
			replace_owned_string(&block.data, dec_read_string_owned(dec), dec.alloc)
		case "is_error":
			block.is_error = dec_read_bool(dec)
		case "input":
			replace_owned_string(&block.input_json, dec_read_raw_owned(dec), dec.alloc)
		case "content":
			kind := dec_peek(dec)
			if dec.err != .None {
				return {}, false
			}
			if kind == .Array {
				if !dec_enter_array(dec) {
					return {}, false
				}
				nested, nok := parse_content_blocks_array(dec)
				if !nok {
					return {}, false
				}
				if raw_data(block.content_blocks) != nil {
					for i in 0 ..< len(block.content_blocks) { content_block_destroy(&block.content_blocks[i], dec.alloc) }
					runtime.delete(block.content_blocks, dec.alloc)
				}
				block.content_blocks = nested
			} else {
				replace_owned_string(&block.content, dec_read_string_owned(dec), dec.alloc)
			}
		case "cache_control":
			kind := dec_peek(dec)
			if dec.err != .None {
				return {}, false
			}
			if kind == .Object {
				if !dec_enter_object(dec) {
					return {}, false
				}
				cfirst := true
				for {
					ckey, cmore := dec_next_field(dec, &cfirst)
					if dec.err != .None {
						return {}, false
					}
					if !cmore { break }
					if ckey == "type" {
						replace_owned_string(&block.cache_control.type, dec_read_string_owned(dec), dec.alloc)
					} else {
						dec_skip(dec)
					}
				}
			} else if kind == .Null {
				dec_read_null(dec)
			} else {
				dec.err = .Invalid_Json
				return {}, false
			}
		case:
			dec_skip(dec)
		}
		if dec.err != .None {
			return {}, false
		}
	}
	success = dec.err == .None
	return block, success
}
@(private, require_results) kind_from_type :: proc(name: string) -> Stream_Event_Kind {
	switch name {
	case "message_start": return .Message_Start
	case "content_block_start": return .Content_Block_Start
	case "content_block_delta": return .Content_Block_Delta
	case "content_block_stop": return .Content_Block_Stop
	case "message_delta": return .Message_Delta
	case "message_stop": return .Message_Stop
	case "ping": return .Ping
	case "error": return .Error
	}
	return .Unknown
}
@(private) parse_delta_object :: proc(dec: ^Dec, ev: ^Stream_Event) -> bool {
	if !dec_enter_object(dec) { return false }
	first := true
	for {
		key, more := dec_next_field(dec, &first)
		if dec.err != .None { return false }
		if !more { break }
		switch key {
		case "type":
			replace_owned_string(&ev.delta_type, dec_read_string_owned(dec), dec.alloc)
		case "text":
			replace_owned_string(&ev.text, dec_read_string_owned(dec), dec.alloc)
		case "partial_json":
			replace_owned_string(&ev.partial_json, dec_read_string_owned(dec), dec.alloc)
		case "thinking":
			replace_owned_string(&ev.thinking, dec_read_string_owned(dec), dec.alloc)
		case "signature":
			replace_owned_string(&ev.signature, dec_read_string_owned(dec), dec.alloc)
		case "stop_reason":
			replace_owned_string(&ev.stop_reason, dec_read_string_owned(dec), dec.alloc)
		case "stop_sequence":
			replace_owned_string(&ev.stop_sequence, dec_read_string_owned(dec), dec.alloc)
		case:
			dec_skip(dec)
		}
		if dec.err != .None { return false }
	}
	return dec.err == .None
}
@(private, require_results) parse_stream_event_with_event :: proc(event_name: string, data: []u8, allocator := context.allocator) -> (ev: Stream_Event, err: Error) {
	alloc := resolve_allocator(allocator)
	ev.allocator = alloc
	ev.message.allocator = alloc
	ev.api_error.allocator = alloc
	dec: Dec
	dec_init(&dec, data, alloc)
	defer dec_destroy(&dec)
	if dec_peek(&dec) != .Object || dec.err != .None {
		if dec.err != .None {
			return Stream_Event{allocator = alloc}, dec.err
		}
		return Stream_Event{allocator = alloc}, .Invalid_Json
	}
	if !dec_enter_object(&dec) {
		return Stream_Event{allocator = alloc}, .Invalid_Json
	}
	success := false
	defer if !success {
		stream_event_destroy(&ev)
	}
	found_type := false
	first := true
	for {
		key, more := dec_next_field(&dec, &first)
		if dec.err != .None { break }
		if !more { break }
		switch key {
		case "type":
			kind_name := dec_read_string_transient(&dec)
			if dec.err != .None { break }
			ev.kind = kind_from_type(kind_name)
			found_type = true
		case "message":
			if dec_peek(&dec) != .Object || !parse_message_object(&dec, &ev.message) {
				if dec.err == .None { dec.err = .Invalid_Json }
				break
			}
		case "index":
			value := dec_read_i64(&dec)
			if dec.err == .None && (value < 0 || value > i64(max(int))) { dec.err = .Invalid_Json }
			if dec.err == .None { ev.index = int(value) }
		case "content_block":
			kind := dec_peek(&dec)
			if dec.err != .None { break }
			if kind == .Object {
				block, bok := parse_content_block_object(&dec)
				if !bok { break }
				ev.content_block = block
			} else if kind == .Null {
				dec_read_null(&dec)
			} else {
				dec.err = .Invalid_Json
			}
		case "delta":
			kind := dec_peek(&dec)
			if dec.err != .None { break }
			if kind == .Object {
				if !parse_delta_object(&dec, &ev) { break }
			} else if kind == .Null {
				dec_read_null(&dec)
			} else {
				dec.err = .Invalid_Json
			}
		case "usage":
			usage, present := parse_usage_object(&dec)
			if dec.err != .None { break }
			ev.usage = usage
			ev.has_usage = present
		case "error":
			kind := dec_peek(&dec)
			if dec.err != .None { break }
			if kind == .Object {
				if !parse_error_envelope_object(&dec, &ev.api_error) { break }
				ev.has_api_error = true
			} else if kind == .Null {
				dec_read_null(&dec)
			} else {
				dec.err = .Invalid_Json
			}
		case:
			dec_skip(&dec)
		}
		if dec.err != .None { break }
	}
	if dec.err == .None { dec_finish(&dec) }
	if dec.err != .None { return ev, dec.err }
	if !found_type { ev.kind = kind_from_type(event_name) }
	success = true
	return ev, .None
}
// parse_stream_event decodes one Anthropic SSE data JSON payload into a typed,
// owned Stream_Event. Release it with stream_event_destroy.
@(require_results) parse_stream_event :: proc(data: []u8, allocator := context.allocator) -> (ev: Stream_Event, err: Error) {
	return parse_stream_event_with_event("", data, allocator)
}
@(private, require_results) map_sse_error :: proc(err: sse.Error) -> Error {
	switch err {
	case .None: return .None
	case .Out_Of_Memory: return .Out_Of_Memory
	case .Closed: return .Closed
	case .Eof: return .Eof
	case .Invalid_Argument, .Line_Too_Long, .Event_Too_Large, .Invalid_Content_Type, .Bad_Status, .Http_Error:
		return .Sse_Error
	}
	return .Sse_Error
}
@(private) valid_event_stream_content_type :: proc(headers: []http.Header) -> bool {
	for header in headers {
		if !http.eq_ignore_case(header.name, "Content-Type") { continue }
		value := trim_ows(header.value)
		for i in 0 ..< len(value) {
			if value[i] == ';' {
				value = trim_ows(value[:i])
				break
			}
		}
		return http.eq_ignore_case(value, sse.CONTENT_TYPE)
	}
	return false
}
// messages_stream opens a streaming POST /v1/messages request and returns after
// the response head is validated. Release with stream_close.
@(require_results) messages_stream :: proc(client: ^Client, req: ^Message_Request, error_info: ^Api_Error_Info = nil, allocator := context.allocator) -> (stream: Message_Stream, err: Error) {
	alloc := resolve_allocator(allocator)
	stream.allocator = alloc
	if error_info != nil { error_info.allocator = alloc }
	if client == nil || len(client.config.api_key) == 0 || req == nil { return stream, .Invalid_Argument }
	body, eerr := encode_stream_request(req, alloc)
	if eerr != .None { return stream, eerr }
	defer runtime.delete(body, alloc)
	url_buf: [2048]u8
	url_text, uok := join_url(client.config.base_url, "/v1/messages", url_buf[:])
	if !uok { return stream, .Invalid_Argument }
	headers, herr := build_headers(client, "application/json", true, nil, alloc)
	if herr != .None { return stream, herr }
	defer if raw_data(headers) != nil {
		runtime.delete(headers, alloc)
	}
	opts := client.config.http_options
	opts.pool = client_pool(client)
	opts.headers = headers
	res, http_err := http.request(.POST, url_text, body, opts, alloc)
	keep_res := false
	defer if !keep_res {
		http.result_destroy(&res)
	}
	if http_err != nil { return stream, map_http_error(http_err) }
	stream.status = res.status
	if res.status < 200 || res.status >= 300 {
		err_body, berr := http.body_read_all(&res, alloc)
		if berr != nil && err_body != nil {
			runtime.delete(err_body, alloc)
			err_body = nil
		}
		info_err := fill_api_error_info(error_info, res.status, res.headers, err_body, alloc)
		if err_body != nil { runtime.delete(err_body, alloc) }
		if info_err != .None { return stream, info_err }
		return stream, .Api_Error
	}
	if !valid_event_stream_content_type(res.headers) { return stream, .Sse_Error }
	sse.parser_init(&stream.parser, {}, alloc)
	stream.res = res
	stream.closed = false
	stream.done = false
	keep_res = true
	return stream, .None
}
// stream_next returns the next typed Anthropic event. Clean end of stream is
// (false, .Eof); release each returned event with stream_event_destroy.
@(require_results) stream_next :: proc(s: ^Message_Stream, out: ^Stream_Event) -> (ok: bool, err: Error) {
	if s == nil || out == nil { return false, .Invalid_Argument }
	if s.closed { return false, .Closed }
	out^ = {}
	if s.done { return false, .Eof }
	for {
		ev: sse.Event
		got, perr := sse.parser_next(&s.parser, &ev)
		if got {
			parsed, aerr := parse_stream_event_with_event(ev.event, transmute([]u8)ev.data, s.allocator)
			if aerr != .None {
				stream_event_destroy(&parsed)
				return false, aerr
			}
			out^ = parsed
			return true, .None
		}
		if perr != .None {
			if perr == .Eof { s.done = true }
			return false, map_sse_error(perr)
		}
		chunk, has_chunk := http.body_next(&s.res)
		if has_chunk {
			_ = sse.parser_feed(&s.parser, chunk)
			continue
		}
		if s.res.body.err != nil { return false, .Http_Error }
		if ferr := sse.parser_finish(&s.parser); ferr != .None { return false, map_sse_error(ferr) }
	}
}
// stream_close abandons an unfinished response without draining so a cancelled
// SSE connection cannot block or poison the pool; idempotent and safe on nil.
stream_close :: proc(s: ^Message_Stream) {
	if s == nil { return }
	if s.res.body.conn != nil { s.res.body.failed = true }
	http.result_destroy(&s.res)
	sse.parser_destroy(&s.parser)
	s^ = Message_Stream{closed = true}
}
