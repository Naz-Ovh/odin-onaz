package ono

import "core:unicode/utf8"

// ws_presence_append_bytes appends raw bytes to a frame buffer.
@(private)
ws_presence_append_bytes :: proc(buf: ^[dynamic]u8, data: []u8) -> bool {
	if len(data) == 0 {
		return true
	}
	_, err := append(buf, ..data)
	return err == nil
}

// ws_presence_append_str appends text to a frame buffer.
@(private)
ws_presence_append_str :: proc(buf: ^[dynamic]u8, text: string) -> bool {
	return ws_presence_append_bytes(buf, transmute([]u8)text)
}

// ws_presence_append_u64 appends one unsigned number in decimal.
@(private)
ws_presence_append_u64 :: proc(buf: ^[dynamic]u8, v: u64) -> bool {
	digits: [20]u8
	n := 0
	x := v
	if x == 0 {
		digits[0] = '0'
		n = 1
	}
	for x > 0 {
		digits[n] = u8('0' + x % 10)
		n += 1
		x /= 10
	}
	for i := n - 1; i >= 0; i -= 1 {
		if _, err := append(buf, digits[i]); err != nil {
			return false
		}
	}
	return true
}

// ws_presence_append_json_string appends one quoted JSON string. Plain runs go out in one
// append; invalid UTF-8 bytes become U+FFFD so the frame stays valid text.
@(private)
ws_presence_append_json_string :: proc(buf: ^[dynamic]u8, text: string) -> bool {
	hex := "0123456789abcdef"
	replacement := [3]u8{0xef, 0xbf, 0xbd}
	if !ws_presence_append_str(buf, "\"") {
		return false
	}
	run := 0
	flush_run :: proc(buf: ^[dynamic]u8, text: string, from, to: int) -> bool {
		if to <= from {
			return true
		}
		return ws_presence_append_str(buf, text[from:to])
	}
	i := 0
	for i < len(text) {
		ch := text[i]
		if ch >= 0x20 && ch != '"' && ch != '\\' {
			if ch < 0x80 {
				i += 1
				continue
			}
			r, width := utf8.decode_rune_in_string(text[i:])
			if r == utf8.RUNE_ERROR && width <= 1 {
				if !flush_run(buf, text, run, i) {
					return false
				}
				if !ws_presence_append_bytes(buf, replacement[:]) {
					return false
				}
				i += 1
				run = i
				continue
			}
			i += max(width, 1)
			continue
		}
		if !flush_run(buf, text, run, i) {
			return false
		}
		switch ch {
		case '"':
			if !ws_presence_append_str(buf, "\\\"") {
				return false
			}
		case '\\':
			if !ws_presence_append_str(buf, "\\\\") {
				return false
			}
		case '\n':
			if !ws_presence_append_str(buf, "\\n") {
				return false
			}
		case '\r':
			if !ws_presence_append_str(buf, "\\r") {
				return false
			}
		case '\t':
			if !ws_presence_append_str(buf, "\\t") {
				return false
			}
		case:
			esc := [6]u8{'\\', 'u', '0', '0', hex[ch >> 4], hex[ch & 0x0f]}
			if !ws_presence_append_bytes(buf, esc[:]) {
				return false
			}
		}
		i += 1
		run = i
	}
	if !flush_run(buf, text, run, len(text)) {
		return false
	}
	return ws_presence_append_str(buf, "\"")
}

// ws_presence_append_member appends one member object with its me JSON text embedded unchanged.
@(private)
ws_presence_append_member :: proc(buf: ^[dynamic]u8, rec: ^Ws_Presence_Record) -> bool {
	if rec == nil {
		return false
	}
	if !ws_presence_append_str(buf, "{\"id\":") {
		return false
	}
	if !ws_presence_append_u64(buf, rec.id) {
		return false
	}
	if !ws_presence_append_str(buf, ",\"user\":") {
		return false
	}
	if !ws_presence_append_json_string(buf, rec.user) {
		return false
	}
	if !ws_presence_append_str(buf, ",\"me\":") {
		return false
	}
	me := rec.me
	if len(me) == 0 {
		me = "null"
	}
	if !ws_presence_append_str(buf, me) {
		return false
	}
	return ws_presence_append_str(buf, "}")
}

// ws_presence_frame_of wraps one encoded payload as a shared text frame.
@(private)
ws_presence_frame_of :: proc(info: ^Ws_Topic_Info, buf: ^[dynamic]u8) -> (^Ws_Frame_Data, bool) {
	if info == nil || info.state == nil {
		return nil, false
	}
	return ws_topic_frame_new(info.state, buf[:])
}

// ws_presence_encode_you makes the you frame of one joining member.
@(private)
ws_presence_encode_you :: proc(info: ^Ws_Topic_Info, id: u64) -> (^Ws_Frame_Data, bool) {
	buf: [dynamic]u8
	buf.allocator = info.allocator
	defer delete(buf)
	ok := ws_presence_append_str(&buf, "{\"event\":\"you\",\"topic\":")
	ok = ok && ws_presence_append_json_string(&buf, info.name)
	ok = ok && ws_presence_append_str(&buf, ",\"data\":{\"id\":")
	ok = ok && ws_presence_append_u64(&buf, id)
	ok = ok && ws_presence_append_str(&buf, "}}")
	if !ok {
		return nil, false
	}
	return ws_presence_frame_of(info, &buf)
}

// ws_presence_encode_list makes the members frame of a whole snapshot in id order.
@(private)
ws_presence_encode_list :: proc(info: ^Ws_Topic_Info, recs: []^Ws_Presence_Record) -> (^Ws_Frame_Data, bool) {
	buf: [dynamic]u8
	buf.allocator = info.allocator
	defer delete(buf)
	ok := ws_presence_append_str(&buf, "{\"event\":\"members\",\"topic\":")
	ok = ok && ws_presence_append_json_string(&buf, info.name)
	ok = ok && ws_presence_append_str(&buf, ",\"data\":[")
	for i in 0 ..< len(recs) {
		if i > 0 {
			ok = ok && ws_presence_append_str(&buf, ",")
		}
		ok = ok && ws_presence_append_member(&buf, recs[i])
	}
	ok = ok && ws_presence_append_str(&buf, "]}")
	if !ok {
		return nil, false
	}
	return ws_presence_frame_of(info, &buf)
}

// ws_presence_encode_change makes the presence frame of one diff.
@(private)
ws_presence_encode_change :: proc(info: ^Ws_Topic_Info, joined: []^Ws_Presence_Record, changed: []^Ws_Presence_Record, left: []u64) -> (^Ws_Frame_Data, bool) {
	buf: [dynamic]u8
	buf.allocator = info.allocator
	defer delete(buf)
	ok := ws_presence_append_str(&buf, "{\"event\":\"presence\",\"topic\":")
	ok = ok && ws_presence_append_json_string(&buf, info.name)
	ok = ok && ws_presence_append_str(&buf, ",\"data\":{\"joined\":[")
	for i in 0 ..< len(joined) {
		if i > 0 {
			ok = ok && ws_presence_append_str(&buf, ",")
		}
		ok = ok && ws_presence_append_member(&buf, joined[i])
	}
	ok = ok && ws_presence_append_str(&buf, "],\"changed\":[")
	for i in 0 ..< len(changed) {
		if i > 0 {
			ok = ok && ws_presence_append_str(&buf, ",")
		}
		ok = ok && ws_presence_append_member(&buf, changed[i])
	}
	ok = ok && ws_presence_append_str(&buf, "],\"left\":[")
	for i in 0 ..< len(left) {
		if i > 0 {
			ok = ok && ws_presence_append_str(&buf, ",")
		}
		ok = ok && ws_presence_append_u64(&buf, left[i])
	}
	ok = ok && ws_presence_append_str(&buf, "]}}")
	if !ok {
		return nil, false
	}
	return ws_presence_frame_of(info, &buf)
}

// ws_presence_encode_count makes the count presence frame used over the list limit.
@(private)
ws_presence_encode_count :: proc(info: ^Ws_Topic_Info, count: int) -> (^Ws_Frame_Data, bool) {
	buf: [dynamic]u8
	buf.allocator = info.allocator
	defer delete(buf)
	ok := ws_presence_append_str(&buf, "{\"event\":\"presence\",\"topic\":")
	ok = ok && ws_presence_append_json_string(&buf, info.name)
	ok = ok && ws_presence_append_str(&buf, ",\"data\":{\"count\":")
	ok = ok && ws_presence_append_u64(&buf, u64(count))
	ok = ok && ws_presence_append_str(&buf, "}}")
	if !ok {
		return nil, false
	}
	return ws_presence_frame_of(info, &buf)
}

// ws_presence_frame_bytes returns the counted queue bytes of the frames of one flight.
@(private)
ws_presence_frame_bytes :: proc(change_frame: ^Ws_Frame_Data, list_frame: ^Ws_Frame_Data, count_frame: ^Ws_Frame_Data) -> int {
	total := 0
	if change_frame != nil {
		total += len(change_frame.plain) + len(change_frame.compressed)
	}
	if list_frame != nil {
		total += len(list_frame.plain) + len(list_frame.compressed)
	}
	if count_frame != nil {
		total += len(count_frame.plain) + len(count_frame.compressed)
	}
	return total
}

