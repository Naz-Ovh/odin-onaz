#+build !freestanding
#+build !js

package multipart

import "core:mem"
import "core:strings"
import "core:testing"

// Collected stream result used by tests; owned by the test's context allocator.
@(private)
Collected_Part :: struct {
	name:         string,
	filename:     string,
	content_type: string,
	headers:      []Header,
	data:         [dynamic]u8,
}

@(private)
collected_destroy :: proc(parts: ^[dynamic]Collected_Part) {
	for i in 0 ..< len(parts^) {
		p := &parts^[i]
		if len(p.name) > 0 {
			delete(p.name)
		}
		if len(p.filename) > 0 {
			delete(p.filename)
		}
		if len(p.content_type) > 0 {
			delete(p.content_type)
		}
		for h in p.headers {
			if len(h.name) > 0 {
				delete(h.name)
			}
			if len(h.value) > 0 {
				delete(h.value)
			}
		}
		if raw_data(p.headers) != nil {
			delete(p.headers)
		}
		if raw_data(p.data) != nil {
			delete(p.data)
		}
	}
	if raw_data(parts^) != nil {
		delete(parts^)
	}
	parts^ = {}
}

@(private)
clone_test_string :: proc(s: string) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	out, err := strings.clone(s)
	if err != nil {
		return "", false
	}
	return out, true
}

@(private)
stream_handle_event :: proc(
	t: ^testing.T,
	parts: ^[dynamic]Collected_Part,
	in_part: ^bool,
	done: ^bool,
	ev: Event,
) -> bool {
	switch ev.kind {
	case .Need_More:
		return true
	case .Part_Start:
		if in_part^ {
			testing.expect(t, false, "Part_Start while a part is open")
			return false
		}
		cp := Collected_Part{}
		name, ok1 := clone_test_string(ev.meta.name)
		fname, ok2 := clone_test_string(ev.meta.filename)
		ctype, ok3 := clone_test_string(ev.meta.content_type)
		if !ok1 || !ok2 || !ok3 {
			testing.expect(t, false, "clone meta failed")
			return false
		}
		cp.name = name
		cp.filename = fname
		cp.content_type = ctype
		if len(ev.meta.headers) > 0 {
			cp.headers = make([]Header, len(ev.meta.headers))
			for i in 0 ..< len(ev.meta.headers) {
				hn, hok1 := clone_test_string(ev.meta.headers[i].name)
				hv, hok2 := clone_test_string(ev.meta.headers[i].value)
				if !hok1 || !hok2 {
					testing.expect(t, false, "clone header failed")
					return false
				}
				cp.headers[i] = Header{name = hn, value = hv}
			}
		}
		if _, aerr := append(parts, cp); aerr != nil {
			testing.expect(t, false, "append collected part failed")
			return false
		}
		in_part^ = true
		return true
	case .Part_Data:
		if !in_part^ || len(parts^) == 0 {
			testing.expect(t, false, "Part_Data without Part_Start")
			return false
		}
		if len(ev.data) > 0 {
			if _, aerr := append(&parts^[len(parts^) - 1].data, ..ev.data); aerr != nil {
				testing.expect(t, false, "append collected data failed")
				return false
			}
		}
		return true
	case .Part_End:
		if !in_part^ {
			testing.expect(t, false, "Part_End without Part_Start")
			return false
		}
		in_part^ = false
		return true
	case .Done:
		if in_part^ {
			testing.expect(t, false, "Done while a part is open")
			return false
		}
		done^ = true
		return true
	}
	return false
}

@(private)
feed_stream :: proc(
	t: ^testing.T,
	body: []u8,
	boundary: string,
	chunk_size: int,
	limits := Limits{},
	allocator := context.allocator,
) -> (parts: [dynamic]Collected_Part, ok: bool) {
	p: Parser
	if err := parser_init(&p, boundary, limits, allocator); err != .None {
		testing.expectf(t, false, "parser_init failed: %v", err)
		return parts, false
	}
	defer parser_destroy(&p)
	ok = true
	done := false
	in_part := false
	offset := 0
	for offset < len(body) && !done && ok {
		end := offset + chunk_size
		if end > len(body) {
			end = len(body)
		}
		rem := body[offset:end]
		for {
			ev, consumed, err := parser_step(&p, rem, false)
			if err != .None {
				testing.expectf(t, false, "parser_step failed: %v", err)
				return parts, false
			}
			if consumed < 0 || consumed > len(rem) {
				testing.expect(t, false, "invalid consumed count")
				return parts, false
			}
			prev_len := len(rem)
			rem = rem[consumed:]
			if ev.kind == .Need_More {
				if consumed != prev_len {
					testing.expect(t, false, "Need_More did not consume all input")
					return parts, false
				}
				break
			}
			if !stream_handle_event(t, &parts, &in_part, &done, ev) {
				return parts, false
			}
			if done {
				break
			}
		}
		offset = end
	}
	for ok && !done {
		ev, _, err := parser_step(&p, nil, true)
		if err != .None {
			testing.expectf(t, false, "eof step failed: %v", err)
			ok = false
			break
		}
		if ev.kind == .Need_More {
			testing.expect(t, false, "unexpected Need_More at eof")
			ok = false
			break
		}
		if !stream_handle_event(t, &parts, &in_part, &done, ev) {
			ok = false
			break
		}
	}
	if ok && in_part {
		testing.expect(t, false, "stream ended with open part")
		ok = false
	}
	return parts, ok
}

@(private)
append_str :: proc(buf: ^[dynamic]u8, s: string) {
	append(buf, ..transmute([]u8)s)
}

@(private)
build_standard_body :: proc(boundary: string) -> (body: [dynamic]u8, bin: [dynamic]u8) {
	append_str(&body, "--")
	append_str(&body, boundary)
	append_str(&body, "\r\nContent-Disposition: form-data; name=\"alpha\"\r\n\r\nhello\r\nworld\r\n")
	append_str(&body, "--")
	append_str(&body, boundary)
	append_str(&body, "\r\nContent-Disposition: form-data; name=\"empty\"\r\n\r\n\r\n")
	append_str(&bin, "\x00\x01\x02hello\r\nworld\r\n--")
	append_str(&bin, boundary)
	append_str(&bin, "X\r\n--")
	append_str(&bin, boundary)
	append_str(&bin, "-X")
	append(&bin, 0xFF)
	append_str(&body, "--")
	append_str(&body, boundary)
	append_str(&body, "\r\nContent-Disposition: form-data; name=\"upload\"; filename=\"data.bin\"\r\nContent-Type: application/octet-stream\r\nX-Note: hi\r\n\r\n")
	append(&body, ..bin[:])
	append_str(&body, "\r\n--")
	append_str(&body, boundary)
	append_str(&body, "--\r\nepilogue ignored")
	return body, bin
}

@(private)
expect_standard_parts :: proc(t: ^testing.T, parts: []Collected_Part, bin: []u8) {
	if !testing.expect_value(t, len(parts), 3) {
		return
	}
	testing.expect_value(t, parts[0].name, "alpha")
	testing.expect_value(t, string(parts[0].data[:]), "hello\r\nworld")
	testing.expect_value(t, parts[1].name, "empty")
	testing.expect_value(t, len(parts[1].data), 0)
	testing.expect_value(t, parts[2].name, "upload")
	testing.expect_value(t, parts[2].filename, "data.bin")
	testing.expect_value(t, parts[2].content_type, "application/octet-stream")
	testing.expect_value(t, len(parts[2].headers), 3)
	testing.expect_value(t, parts[2].headers[1].name, "Content-Type")
	testing.expect_value(t, parts[2].headers[2].value, "hi")
	testing.expect_value(t, len(parts[2].data), len(bin))
	if len(parts[2].data) == len(bin) {
		for i in 0 ..< len(bin) {
			if parts[2].data[i] != bin[i] {
				testing.expectf(t, false, "binary payload mismatch at %d", i)
				return
			}
		}
	}
}

@(test)
test_parse_all_fields_binary_and_zero_copy :: proc(t: ^testing.T) {
	boundary := "test-boundary-1234"
	body, bin := build_standard_body(boundary)
	defer delete(body)
	defer delete(bin)
	form, err := parse_all(body[:], boundary)
	testing.expect_value(t, err, Error.None)
	defer form_destroy(&form)
	testing.expect_value(t, len(form.parts), 3)
	if len(form.parts) != 3 {
		return
	}
	testing.expect_value(t, form.parts[0].name, "alpha")
	testing.expect_value(t, string(form.parts[0].body), "hello\r\nworld")
	testing.expect_value(t, form.parts[1].name, "empty")
	testing.expect_value(t, len(form.parts[1].body), 0)
	testing.expect_value(t, form.parts[2].filename, "data.bin")
	testing.expect_value(t, form.parts[2].content_type, "application/octet-stream")
	testing.expect_value(t, len(form.parts[2].headers), 3)
	testing.expect_value(t, form.parts[2].headers[2].name, "X-Note")
	testing.expect_value(t, form.parts[2].headers[2].value, "hi")
	testing.expect_value(t, len(form.parts[2].body), len(bin))
	if len(form.parts[2].body) == len(bin) {
		for i in 0 ..< len(bin) {
			testing.expect_value(t, form.parts[2].body[i], bin[i])
		}
	}
	// Payload must be a view into body, not a copy.
	body_base := uintptr(raw_data(body[:]))
	part_ptr := uintptr(raw_data(form.parts[2].body))
	testing.expect(t, part_ptr >= body_base && part_ptr < body_base + uintptr(len(body)))
	value, ok := form_value(&form, "alpha")
	testing.expect(t, ok)
	testing.expect_value(t, value, "hello\r\nworld")
	_, missing := form_value(&form, "upload")
	testing.expect(t, !missing)
	file, fok := form_file(&form, "upload")
	testing.expect(t, fok)
	testing.expect_value(t, file.filename, "data.bin")
	testing.expect_value(t, len(file.body), len(bin))
}

@(test)
test_stream_chunk_torture_and_splits :: proc(t: ^testing.T) {
	boundary := "chunk-boundary"
	body, bin := build_standard_body(boundary)
	defer delete(body)
	defer delete(bin)
	chunk_sizes := []int{1, 2, 3, 5, 7, len(boundary), len(boundary) + 1, 16, 64, len(body)}
	for size in chunk_sizes {
		parts, ok := feed_stream(t, body[:], boundary, size)
		if ok {
			expect_standard_parts(t, parts[:], bin[:])
		}
		collected_destroy(&parts)
	}
	// Explicit LF-only line endings, transport padding, preamble and epilogue.
	lf_body := transmute([]u8)string(
		"preamble line\n--lf-b \t \nContent-Disposition: form-data; name=\"x\"\n\nline1\nline2\n--lf-b--\nignored epilogue",
	)
	lf_form, lerr := parse_all(lf_body, "lf-b")
	testing.expect_value(t, lerr, Error.None)
	defer form_destroy(&lf_form)
	testing.expect_value(t, len(lf_form.parts), 1)
	if len(lf_form.parts) == 1 {
		testing.expect_value(t, lf_form.parts[0].name, "x")
		testing.expect_value(t, string(lf_form.parts[0].body), "line1\nline2")
	}
	lf_parts, lf_ok := feed_stream(t, lf_body, "lf-b", 1)
	if lf_ok && testing.expect_value(t, len(lf_parts), 1) {
		testing.expect_value(t, string(lf_parts[0].data[:]), "line1\nline2")
	}
	collected_destroy(&lf_parts)
}

@(test)
test_quoted_escaped_and_rfc5987_filenames :: proc(t: ^testing.T) {
	body := transmute([]u8)string(
		"--b\r\nContent-Disposition: form-data; name=\"esc\"; filename=\"a\\\"b\\\\c.txt\"\r\n\r\nDATA1\r\n" +
		"--b\r\nContent-Disposition: form-data; name=\"star\"; filename=\"fallback.txt\"; filename*=UTF-8''%E2%9C%93%20file.txt\r\n\r\nDATA2\r\n" +
		"--b\r\nContent-Disposition: form-data; name=\"lang\"; filename*=utf-8'en'%65%20%2B%20f.txt\r\n\r\nDATA3\r\n" +
		"--b--\r\n",
	)
	form, err := parse_all(body, "b")
	testing.expect_value(t, err, Error.None)
	defer form_destroy(&form)
	testing.expect_value(t, len(form.parts), 3)
	if len(form.parts) != 3 {
		return
	}
	testing.expect_value(t, form.parts[0].filename, "a\"b\\c.txt")
	testing.expect_value(t, string(form.parts[0].body), "DATA1")
	testing.expect_value(t, form.parts[1].filename, "\xE2\x9C\x93 file.txt")
	testing.expect_value(t, form.parts[1].name, "star")
	testing.expect_value(t, string(form.parts[1].body), "DATA2")
	testing.expect_value(t, form.parts[2].filename, "e + f.txt")
	parts, ok := feed_stream(t, body, "b", 1)
	if ok && testing.expect_value(t, len(parts), 3) {
		testing.expect_value(t, parts[0].filename, "a\"b\\c.txt")
		testing.expect_value(t, parts[1].filename, "\xE2\x9C\x93 file.txt")
		testing.expect_value(t, parts[2].filename, "e + f.txt")
	}
	collected_destroy(&parts)
}

@(test)
test_parse_content_type_boundary :: proc(t: ^testing.T) {
	cases := []struct {
		input: string,
		want:  string,
		ok:    bool,
	}{
		{"multipart/form-data; boundary=abc", "abc", true},
		{"multipart/form-data; boundary=\"a b\"", "a b", true},
		{"Multipart/Form-Data; charset=utf-8; BOUNDARY=xyz", "xyz", true},
		{"multipart/form-data; boundary=abc; extra=1", "abc", true},
		{" text/plain; boundary=abc", "", false},
		{"multipart/form-data", "", false},
		{"multipart/form-data; boundary=\"\"", "", false},
	}
	for tc in cases {
		got, ok := parse_content_type_boundary(tc.input)
		testing.expect_value(t, ok, tc.ok)
		if ok {
			testing.expect_value(t, got, tc.want)
		}
	}
}

@(test)
test_invalid_headers_and_boundaries :: proc(t: ^testing.T) {
	bad_bodies := []string{
		"--b\r\nBadHeader\r\n\r\nx\r\n--b--\r\n",
		"--b\r\nBad Header: x\r\n\r\nx\r\n--b--\r\n",
		"--b\r\nContent-Disposition: form-data; name=\"unclosed\r\n\r\nx\r\n--b--\r\n",
		"--b\r\nContent-Disposition: form-data; name=\"n\"; filename*=UTF-8''%ZZ\r\n\r\nx\r\n--b--\r\n",
		"--b\r\nX-Test: a\rb\r\n\r\nx\r\n--b--\r\n",
		"--b\r\nContent-Disposition: form-data; name=\"n\"\r\n\r\nmissing close",
	}
	for text in bad_bodies {
		form, err := parse_all(transmute([]u8)string(text), "b")
		testing.expect(t, err != Error.None, "expected parse_all error")
		form_destroy(&form)
	}
	form, err := parse_all(transmute([]u8)string("no boundary here"), "b")
	testing.expect(t, err != Error.None)
	form_destroy(&form)
	for bad in ([]string{"", "bad\r\n", "bad\\", "01234567890123456789012345678901234567890123456789012345678901234567890"}) {
		_, berr := parse_all(transmute([]u8)string("--b--\r\n"), bad)
		testing.expect_value(t, berr, Error.Invalid_Boundary)
		p: Parser
		testing.expect_value(t, parser_init(&p, bad), Error.Invalid_Boundary)
		parser_destroy(&p)
	}
}

@(test)
test_limits :: proc(t: ^testing.T) {
	body, bin := build_standard_body("lim")
	defer delete(body)
	defer delete(bin)
	form, err := parse_all(body[:], "lim", Limits{max_parts = 2})
	testing.expect_value(t, err, Error.Limit_Exceeded)
	form_destroy(&form)
	form2, err2 := parse_all(body[:], "lim", Limits{max_header_bytes = 12})
	testing.expect_value(t, err2, Error.Limit_Exceeded)
	form_destroy(&form2)
	form3, err3 := parse_all(body[:], "lim", Limits{max_headers_per_part = 2})
	testing.expect_value(t, err3, Error.Limit_Exceeded)
	form_destroy(&form3)
	form4, err4 := parse_all(body[:], "lim", Limits{max_part_bytes = i64(len(bin) - 1)})
	testing.expect_value(t, err4, Error.Limit_Exceeded)
	form_destroy(&form4)
	// Streaming parser enforces the same part byte limit.
	sp: Parser
	testing.expect_value(t, parser_init(&sp, "lim", Limits{max_part_bytes = i64(len(bin) - 1)}), Error.None)
	defer parser_destroy(&sp)
	hit_limit := false
	offset := 0
	for offset < len(body) && !hit_limit {
		end := min(offset + 7, len(body))
		rem := body[offset:end]
		for {
			ev, consumed, serr := parser_step(&sp, rem, false)
			if serr == Error.Limit_Exceeded {
				hit_limit = true
				break
			}
			testing.expect_value(t, serr, Error.None)
			rem = rem[consumed:]
			if ev.kind == .Need_More || ev.kind == .Done {
				break
			}
		}
		offset = end
	}
	testing.expect(t, hit_limit)
}

@(test)
test_writer_round_trip_and_injection :: proc(t: ^testing.T) {
	buf: [dynamic]u8
	defer delete(buf)
	w: Writer
	testing.expect_value(t, writer_init(&w, &buf, "wboundary"), Error.None)
	testing.expect_value(t, writer_write_field(&w, "field", transmute([]u8)string("value\r\n")), Error.None)
	evil := "evil\"\r\nX-Injected: 1"
	testing.expect_value(t, writer_write_field(&w, evil, transmute([]u8)string("safe")), Error.None)
	bin := []u8{0, 1, 2, 0xFF, '\r', '\n'}
	testing.expect_value(
		t,
		writer_write_file(&w, "file", "a\"b\r\nc\\d.bin", "application/octet-stream", bin),
		Error.None,
	)
	headers := []Header{{name = "X-Part", value = "yes"}}
	testing.expect_value(t, writer_write_part(&w, headers, transmute([]u8)string("raw")), Error.None)
	testing.expect_value(t, writer_close(&w), Error.None)
	testing.expect_value(t, writer_close(&w), Error.None)
	testing.expect_value(t, writer_write_field(&w, "late", nil), Error.Malformed)
	ct, cerr := writer_content_type(&w, context.allocator)
	testing.expect_value(t, cerr, Error.None)
	defer delete(ct)
	parsed_boundary, bok := parse_content_type_boundary(ct)
	testing.expect(t, bok)
	testing.expect_value(t, parsed_boundary, "wboundary")
	// Injection must not create a raw CRLF header line or header.
	raw := string(buf[:])
	testing.expect(t, !strings.contains(raw, "\r\nX-Injected:"))
	form, err := parse_all(buf[:], "wboundary")
	testing.expect_value(t, err, Error.None)
	defer form_destroy(&form)
	testing.expect_value(t, len(form.parts), 4)
	if len(form.parts) != 4 {
		return
	}
	testing.expect_value(t, form.parts[0].name, "field")
	testing.expect_value(t, string(form.parts[0].body), "value\r\n")
	testing.expect(t, strings.has_prefix(form.parts[1].name, "evil\""))
	testing.expect(t, !strings.contains(form.parts[1].name, "\r"))
	testing.expect(t, !strings.contains(form.parts[1].name, "\n"))
	testing.expect_value(t, len(form.parts[1].headers), 1)
	testing.expect_value(t, form.parts[2].filename, "a\"b%0D%0Ac\\d.bin")
	testing.expect_value(t, form.parts[2].content_type, "application/octet-stream")
	testing.expect_value(t, len(form.parts[2].body), len(bin))
	testing.expect_value(t, form.parts[3].headers[0].name, "X-Part")
	testing.expect_value(t, string(form.parts[3].body), "raw")
	// Invalid part header/Content-Type values are rejected.
	bad_w: Writer
	bad_buf: [dynamic]u8
	defer delete(bad_buf)
	testing.expect_value(t, writer_init(&bad_w, &bad_buf, "wb"), Error.None)
	bad_headers := []Header{{name = "X-Bad", value = "v\r\nInjected: 1"}}
	testing.expect_value(t, writer_write_part(&bad_w, bad_headers, nil), Error.Invalid_Header)
	testing.expect_value(t, writer_write_file(&bad_w, "f", "f.txt", "text/plain\r\nX: 1", nil), Error.Invalid_Header)
	// Writer output also parses through the streaming parser.
	stream_parts, sok := feed_stream(t, buf[:], "wboundary", 3)
	if sok {
		testing.expect_value(t, len(stream_parts), 4)
	}
	collected_destroy(&stream_parts)
}

@(test)
test_zero_init_and_tracking_allocator :: proc(t: ^testing.T) {
	// Zero values are safe to destroy/step without crashing.
	z: Parser
	_, _, zerr := parser_step(&z, nil, true)
	testing.expect(t, zerr != Error.None)
	parser_destroy(&z)
	var_form: Form
	form_destroy(&var_form)
	_, _ = form_value(nil, "x")
	_, _ = form_file(nil, "x")
	// Zero-value writer is rejected cleanly.
	zw: Writer
	_, zwerr := writer_content_type(&zw)
	testing.expect(t, zwerr != Error.None)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	boundary := "zero-leak-boundary"
	body, bin := build_standard_body(boundary)
	defer delete(body)
	defer delete(bin)
	// Parser allocations balance after parser_destroy.
	p: Parser
	testing.expect_value(t, parser_init(&p, boundary, Limits{}, alloc), Error.None)
	rem := body[:]
	for len(rem) > 0 {
		ev, consumed, err := parser_step(&p, rem, false)
		testing.expect_value(t, err, Error.None)
		rem = rem[consumed:]
		if ev.kind == .Done {
			break
		}
		if ev.kind == .Need_More {
			break
		}
	}
	testing.expect_value(t, parser_reset(&p, boundary), Error.None)
	_, _, reset_step_err := parser_step(&p, body[:], false)
	testing.expect_value(t, reset_step_err, Error.None)
	parser_destroy(&p)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	// DOM allocations balance after form_destroy.
	form, err := parse_all(body[:], boundary, Limits{}, alloc)
	testing.expect_value(t, err, Error.None)
	form_destroy(&form)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	// writer_content_type allocation is caller-owned.
	wbuf: [dynamic]u8
	defer delete(wbuf)
	w: Writer
	testing.expect_value(t, writer_init(&w, &wbuf, boundary), Error.None)
	ct, cerr := writer_content_type(&w, alloc)
	testing.expect_value(t, cerr, Error.None)
	delete(ct, alloc)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
