package access_log

import "core:mem"
import "core:testing"
import "core:time"
import njson "onaz:encoding/njson"

@(thread_local, private)
alog_test_out: [131072]u8
@(thread_local, private)
alog_test_out_len: int

@(private)
alog_test_output :: proc(lines: []u8) {
	room := len(alog_test_out) - alog_test_out_len
	n := min(len(lines), room)
	if n > 0 {
		copy(alog_test_out[alog_test_out_len:alog_test_out_len + n], lines[:n])
		alog_test_out_len += n
	}
}

@(private)
alog_test_reset :: proc() {
	alog_test_out_len = 0
}

@(private)
alog_test_view :: proc() -> string {
	return string(alog_test_out[:alog_test_out_len])
}

@(private)
alog_rng_next :: proc(state: ^u64) -> u8 {
	state^ = state^ * 6364136223846793005 + 1442695040888963407
	return u8(state^ >> 33)
}

// alog_check_json_lines reads every line with njson and returns the objects.
@(private)
alog_check_json_lines :: proc(t: ^testing.T, text: string, want_fields: int) {
	pos := 0
	lines := 0
	for pos < len(text) {
		end := pos
		for end < len(text) && text[end] != '\n' {
			end += 1
		}
		if !testing.expect(t, end < len(text), "JSON line has no newline") {
			return
		}
		line := text[pos:end]
		doc, perr := njson.parse(line)
		if !testing.expectf(t, perr.code == .None, "invalid JSON line: %v: %s", perr, line) {
			return
		}
		it := njson.object_iter(&doc, doc.root)
		n := 0
		for key, val in njson.object_iter_next(&it) {
			_ = key
			_ = val
			n += 1
		}
		testing.expect_value(t, n, want_fields)
		njson.document_destroy(&doc)
		lines += 1
		pos = end + 1
	}
	testing.expect(t, lines > 0, "no JSON line was written")
}

@(test)
test_access_log_json_random_bytes :: proc(t: ^testing.T) {
	alog_test_reset()
	buf: Log_Buffer
	fields: Log_Fields = {.Time, .Method, .Path, .Query, .Status, .Bytes, .Duration, .Address, .User_Agent, .Referer, .Request_Id, .Route}
	if !testing.expect(t, log_buffer_init(&buf, 512, .Json, fields, alog_test_output)) {
		return
	}
	defer log_buffer_destroy(&buf)
	state := u64(0x123456789abcdef)
	for rec_i in 0 ..< 120 {
		raw: [8][48]u8
		lens: [8]int
		for f in 0 ..< 8 {
			ln := int(alog_rng_next(&state) % 47)
			lens[f] = ln
			for j in 0 ..< ln {
				raw[f][j] = alog_rng_next(&state)
			}
		}
		r := Log_Record{
			time_unix_ns = 1_767_000_000_000_000_000 + i64(rec_i) * 1_000_000,
			duration_ns = i64(rec_i) * 7 - 100,
			body_bytes = i64(rec_i) * 11,
			status = u16(200 + rec_i % 5),
			method = string(raw[0][:lens[0]]),
			path = string(raw[1][:lens[1]]),
			query = string(raw[2][:lens[2]]),
			address = string(raw[3][:lens[3]]),
			user_agent = string(raw[4][:lens[4]]),
			referer = string(raw[5][:lens[5]]),
			request_id = string(raw[6][:lens[6]]),
			route = string(raw[7][:lens[7]]),
		}
		log_buffer_add(&buf, &r)
	}
	log_buffer_flush(&buf)
	text := alog_test_view()
	alog_check_json_lines(t, text, LOG_FIELD_COUNT)
}

@(test)
test_access_log_text_forging_and_cut :: proc(t: ^testing.T) {
	alog_test_reset()
	buf: Log_Buffer
	fields: Log_Fields = {.Method, .Path, .Status}
	if !testing.expect(t, log_buffer_init(&buf, 48, .Text, fields, alog_test_output)) {
		return
	}
	defer log_buffer_destroy(&buf)
	r := Log_Record{
		time_unix_ns = 1_767_000_000_000_000_000,
		status = 418,
		method = "GE\nT",
		path = ALOG_FORGE_PATH,
	}
	log_buffer_add(&buf, &r)
	log_buffer_add(&buf, &r)
	log_buffer_flush(&buf)
	text := alog_test_view()
	pos := 0
	lines := 0
	for pos < len(text) {
		end := pos
		for end < len(text) && text[end] != '\n' {
			end += 1
		}
		if !testing.expect(t, end < len(text), "text line has no newline") {
			return
		}
		line := text[pos:end]
		testing.expectf(t, len(line) <= 47, "text line %d bytes over buffer", len(line))
		testing.expect(t, alog_find_mark(line), "cut line has no mark")
		testing.expect(t, !alog_has_control(line), "text line still has control bytes")
		lines += 1
		pos = end + 1
	}
	testing.expect_value(t, lines, 2)
}

@(test)
test_access_log_random_cut_lines :: proc(t: ^testing.T) {
	for size in ([]int{32, 48, 64, 96}) {
		alog_test_reset()
		buf: Log_Buffer
		fields: Log_Fields = {.Time, .Method, .Path, .Query, .Status, .Bytes, .Duration, .Address, .User_Agent, .Referer, .Request_Id, .Route}
		if !testing.expect(t, log_buffer_init(&buf, size, .Json, fields, alog_test_output)) {
			return
		}
		state := u64(size) * 7919
		for _ in 0 ..< 20 {
			raw: [8][64]u8
			lens: [8]int
			for f in 0 ..< 8 {
				ln := int(alog_rng_next(&state) % 61)
				lens[f] = ln
				for j in 0 ..< ln {
					raw[f][j] = alog_rng_next(&state)
				}
			}
			r := Log_Record{
				time_unix_ns = 1_767_000_000_000_000_000,
				status = 200,
				method = string(raw[0][:lens[0]]),
				path = string(raw[1][:lens[1]]),
				query = string(raw[2][:lens[2]]),
				address = string(raw[3][:lens[3]]),
				user_agent = string(raw[4][:lens[4]]),
				referer = string(raw[5][:lens[5]]),
				request_id = string(raw[6][:lens[6]]),
				route = string(raw[7][:lens[7]]),
			}
			log_buffer_add(&buf, &r)
		}
		log_buffer_flush(&buf)
		text := alog_test_view()
		pos := 0
		for pos < len(text) {
			end := pos
			for end < len(text) && text[end] != '\n' {
				end += 1
			}
			if !testing.expect(t, end < len(text) && end - pos <= size - 1, "cut line size") {
				break
			}
			doc, perr := njson.parse(text[pos:end])
			if testing.expectf(t, perr.code == .None, "cut line is not JSON: %v", perr) {
				njson.document_destroy(&doc)
			}
			pos = end + 1
		}
		log_buffer_destroy(&buf)
	}
}

@(private)
ALOG_LONG_PATH :: "/very/long/path/that/does/not/fit/in/a/small/line/buffer/at/all"

@(private)
ALOG_LONG_METHOD :: "METHOD_/very/long/path/that/does/not/fit/in/a/small/line/buffer/at/all"

@(private)
ALOG_FORGE_PATH :: "/a\"b\\c\r\t\x00\xff/very/long/path/that/does/not/fit/in/a/small/line/buffer/at/all"

@(private)
alog_find_mark :: proc(line: string) -> bool {
	for i in 0 ..= len(line) - 3 {
		if line[i] == '.' && line[i + 1] == '.' && line[i + 2] == '.' {
			return true
		}
	}
	return false
}

@(private)
alog_has_control :: proc(line: string) -> bool {
	for c in transmute([]u8)line {
		if c < 0x20 || c == 0x7f {
			return true
		}
	}
	return false
}

@(test)
test_access_log_json_cut_is_valid :: proc(t: ^testing.T) {
	alog_test_reset()
	buf: Log_Buffer
	fields: Log_Fields = {.Time, .Method, .Path}
	if !testing.expect(t, log_buffer_init(&buf, 80, .Json, fields, alog_test_output)) {
		return
	}
	defer log_buffer_destroy(&buf)
	r := Log_Record{
		time_unix_ns = 1_767_000_000_123_000_000,
		method = ALOG_LONG_METHOD,
		path = ALOG_LONG_PATH,
	}
	log_buffer_add(&buf, &r)
	log_buffer_flush(&buf)
	text := alog_test_view()
	alog_check_json_lines(t, text, 3)
	testing.expect(t, alog_find_mark(text), "cut JSON line has no mark")
	testing.expectf(t, len(text) <= 80, "cut JSON line is %d bytes", len(text))
}

@(test)
test_access_log_time_rfc3339_milliseconds :: proc(t: ^testing.T) {
	alog_test_reset()
	buf: Log_Buffer
	fields: Log_Fields = {.Time}
	if !testing.expect(t, log_buffer_init(&buf, 128, .Json, fields, alog_test_output)) {
		return
	}
	defer log_buffer_destroy(&buf)
	base, ok := time.components_to_time(2026, 12, 27, 12, 34, 56, 789_000_000)
	if !testing.expect(t, ok, "time components") {
		return
	}
	ns := time.time_to_unix_nano(base)
	r := Log_Record{time_unix_ns = ns}
	log_buffer_add(&buf, &r)
	r.time_unix_ns = ns + 7_000_000
	log_buffer_add(&buf, &r)
	log_buffer_flush(&buf)
	text := alog_test_view()
	testing.expect(t, alog_contains(text, `2026-12-27T12:34:56.789Z`), "first time")
	testing.expect(t, alog_contains(text, `2026-12-27T12:34:56.796Z`), "second time")
}

@(private)
alog_contains :: proc(haystack, needle: string) -> bool {
	if len(needle) == 0 || len(needle) > len(haystack) {
		return false
	}
	for i in 0 ..= len(haystack) - len(needle) {
		if haystack[i:i + len(needle)] == needle {
			return true
		}
	}
	return false
}

@(test)
test_access_log_init_flush_destroy :: proc(t: ^testing.T) {
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	alloc := mem.tracking_allocator(&tracking)
	alog_test_reset()
	buf: Log_Buffer
	testing.expect(t, !log_buffer_init(&buf, 2, .Json, {.Time}, alog_test_output, alloc), "tiny json buffer")
	testing.expect(t, !log_buffer_init(&buf, 64, .Json, {.Time}, nil, alloc), "nil output")
	testing.expect(t, log_buffer_init(&buf, 128, .Text, {.Method}, alog_test_output, alloc), "init")
	r := Log_Record{method = "GET"}
	for _ in 0 ..< 50 {
		log_buffer_add(&buf, &r)
	}
	log_buffer_destroy(&buf)
	testing.expect(t, alog_test_out_len > 0, "destroy did not flush")
	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, len(tracking.bad_free_array), 0)
}
