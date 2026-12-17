package ws_codec

import "core:testing"

Recorded :: struct {
	tag:  int, // 0 text, 1 binary, 2 ping, 3 pong, 4 close
	data: []u8,
	code: u16,
	kind: Message_Kind,
}

record_event :: proc(ev: Event, allocator := context.allocator) -> (Recorded, bool) {
	switch v in ev {
	case Message:
		d := make([]u8, len(v.data), allocator)
		copy(d, v.data)
		return {tag = 0 if v.kind == .Text else 1, data = d, code = 0, kind = v.kind}, true
	case Ping:
		d := make([]u8, len(v.data), allocator)
		copy(d, v.data)
		return {tag = 2, data = d}, true
	case Pong:
		d := make([]u8, len(v.data), allocator)
		copy(d, v.data)
		return {tag = 3, data = d}, true
	case Close:
		d := make([]u8, len(v.reason), allocator)
		copy(d, v.reason)
		return {tag = 4, data = d, code = v.code}, true
	}
	return {}, false
}

// run_stream feeds stream to c in chunks of at most chunk bytes,
// advancing by consumed, and records every event (data copied).
run_stream :: proc(c: ^Codec, stream: []u8, chunk: int, allocator := context.allocator) -> ([]Recorded, Error) {
	out: [dynamic]Recorded
	out.allocator = allocator
	pos := 0
	for pos < len(stream) {
		end := min(pos + chunk, len(stream))
		n, ev, err := feed(c, stream[pos:end])
		if err != .None && err != .Need_More {
			for r in out {
				delete(r.data, allocator)
			}
			delete(out)
			return nil, err
		}
		if rec, ok := record_event(ev, allocator); ok {
			append(&out, rec)
		}
		pos += n
		if n == 0 && err == .Need_More {
			for r in out {
				delete(r.data, allocator)
			}
			delete(out)
			return nil, .Protocol
		}
	}
	return out[:], .None
}

delete_recorded :: proc(recs: []Recorded, allocator := context.allocator) {
	for r in recs {
		delete(r.data, allocator)
	}
	delete(recs, allocator)
}

recorded_equal :: proc(a, b: []Recorded) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i].tag != b[i].tag || a[i].code != b[i].code || !bytes_equal(a[i].data, b[i].data) {
			return false
		}
	}
	return true
}

concat_frames :: proc(parts: ..[]u8, allocator := context.allocator) -> []u8 {
	total := 0
	for p in parts {
		total += len(p)
	}
	out := make([]u8, total, allocator)
	pos := 0
	for p in parts {
		copy(out[pos:], p)
		pos += len(p)
	}
	return out
}

@(test)
test_rfc6455_server_frames :: proc(t: ^testing.T) {
	// Unmasked "Hello" (RFC 6455 §5.7).
	{
		c: Codec
		defer codec_destroy(&c)
		testing.expect(t, codec_init(&c, .Client) == .None)
		frame := []u8{0x81, 0x05, 'H', 'e', 'l', 'l', 'o'}
		recs, err := run_stream(&c, frame, 64)
		defer delete_recorded(recs)
		testing.expect(t, err == .None && len(recs) == 1 && recs[0].tag == 0 && string(recs[0].data) == "Hello")
	}
	// Fragmented "Hel" + "lo".
	{
		c: Codec
		defer codec_destroy(&c)
		testing.expect(t, codec_init(&c, .Client) == .None)
		stream := []u8{0x01, 0x03, 'H', 'e', 'l', 0x80, 0x02, 'l', 'o'}
		recs, err := run_stream(&c, stream, 64)
		defer delete_recorded(recs)
		testing.expect(t, err == .None && len(recs) == 1 && string(recs[0].data) == "Hello")
	}
	// Ping and Pong.
	{
		c: Codec
		defer codec_destroy(&c)
		testing.expect(t, codec_init(&c, .Client) == .None)
		stream := []u8{0x89, 0x05, 'H', 'e', 'l', 'l', 'o', 0x8a, 0x05, 'H', 'e', 'l', 'l', 'o'}
		recs, err := run_stream(&c, stream, 64)
		defer delete_recorded(recs)
		testing.expect(t, err == .None && len(recs) == 2 && recs[0].tag == 2 && recs[1].tag == 3)
	}
}

@(test)
test_rfc6455_client_masked :: proc(t: ^testing.T) {
	// Masked "Hello" with key 37 fa 21 3d (RFC 6455 §5.7), fed to a server.
	c: Codec
	defer codec_destroy(&c)
	testing.expect(t, codec_init(&c, .Server) == .None)
	buf := []u8{0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58}
	n, ev, err := feed(&c, buf)
	msg, is_msg := ev.(Message)
	testing.expect(t, err == .None && n == len(buf) && is_msg && string(msg.data) == "Hello")
	// Unmasking happened in place in the caller's buffer.
	testing.expect(t, string(buf[6:]) == "Hello")
}

@(test)
test_rfc6455_length_forms :: proc(t: ^testing.T) {
	// 256-byte binary (16-bit length form).
	{
		c: Codec
		defer codec_destroy(&c)
		testing.expect(t, codec_init(&c, .Client) == .None)
		payload := make([]u8, 256)
		defer delete(payload)
		for i in 0 ..< 256 {
			payload[i] = u8(i)
		}
		frame := make([]u8, 4 + 256)
		defer delete(frame)
		frame[0] = 0x82
		frame[1] = 0x7e
		frame[2] = 0x01
		frame[3] = 0x00
		copy(frame[4:], payload)
		recs, err := run_stream(&c, frame, 1024)
		defer delete_recorded(recs)
		testing.expect(t, err == .None && len(recs) == 1 && bytes_equal(recs[0].data, payload))
	}
	// 64 KiB binary (64-bit length form).
	{
		c: Codec
		defer codec_destroy(&c)
		testing.expect(t, codec_init(&c, .Client) == .None)
		payload := make([]u8, 65536)
		defer delete(payload)
		for i in 0 ..< len(payload) {
			payload[i] = u8(i * 7)
		}
		frame := make([]u8, 10 + len(payload))
		defer delete(frame)
		frame[0] = 0x82
		frame[1] = 0x7f
		frame[7] = 0x01 // length 0x0000000000010000
		copy(frame[10:], payload)
		recs, err := run_stream(&c, frame, 1 << 20)
		defer delete_recorded(recs)
		testing.expect(t, err == .None && len(recs) == 1 && bytes_equal(recs[0].data, payload))
	}
}

@(test)
test_split_every_point :: proc(t: ^testing.T) {
	// A stream with fragments, interleaved ping, binary and close.
	frag1 := []u8{0x01, 0x03, 'H', 'e', 'l'}
	ping := []u8{0x89, 0x01, 'x'}
	frag2 := []u8{0x80, 0x02, 'l', 'o'}
	bin := make([]u8, 4 + 300)
	defer delete(bin)
	bin[0] = 0x82
	bin[1] = 0x7e
	bin[2] = 0x01
	bin[3] = 0x2c
	for i in 0 ..< 300 {
		bin[4 + i] = u8(i % 251)
	}
	close_f := []u8{0x88, 0x05, 0x03, 0xe8, 'b', 'y', 'e'}
	stream := concat_frames(frag1, ping, frag2, bin, close_f)
	defer delete(stream)
	// Reference run, one chunk.
	ref: []Recorded
	{
		c: Codec
		defer codec_destroy(&c)
		testing.expect(t, codec_init(&c, .Client) == .None)
		recs, err := run_stream(&c, stream, len(stream))
		testing.expect(t, err == .None && len(recs) == 4)
		ref = recs
	}
	defer delete_recorded(ref)
	testing.expect(t, ref[0].tag == 2 && string(ref[0].data) == "x")
	testing.expect(t, ref[1].tag == 0 && string(ref[1].data) == "Hello")
	testing.expect(t, ref[2].tag == 1 && len(ref[2].data) == 300)
	testing.expect(t, ref[3].tag == 4 && ref[3].code == 1000 && string(ref[3].data) == "bye")
	// Every chunk size gives identical events.
	for chunk in 1 ..= len(stream) {
		c: Codec
		testing.expect(t, codec_init(&c, .Client) == .None)
		recs, err := run_stream(&c, stream, chunk)
		testing.expect(t, err == .None)
		testing.expect(t, recorded_equal(recs, ref))
		delete_recorded(recs)
		codec_destroy(&c)
	}
}

@(test)
test_control_interleaved :: proc(t: ^testing.T) {
	c: Codec
	defer codec_destroy(&c)
	testing.expect(t, codec_init(&c, .Client) == .None)
	stream := []u8{0x01, 0x03, 'H', 'e', 'l', 0x89, 0x02, 'p', '1', 0x80, 0x02, 'l', 'o'}
	recs, err := run_stream(&c, stream, 3)
	defer delete_recorded(recs)
	testing.expect(t, err == .None && len(recs) == 2)
	testing.expect(t, recs[0].tag == 2 && string(recs[0].data) == "p1")
	testing.expect(t, recs[1].tag == 0 && string(recs[1].data) == "Hello")
}

@(test)
test_utf8_split_fragments :: proc(t: ^testing.T) {
	// Valid: "cafe" + U+00E9 (c3 a9) split across fragments.
	{
		c: Codec
		defer codec_destroy(&c)
		testing.expect(t, codec_init(&c, .Client) == .None)
		stream := []u8{0x01, 0x05, 'c', 'a', 'f', 'e', 0xc3, 0x80, 0x01, 0xa9}
		recs, err := run_stream(&c, stream, 2)
		defer delete_recorded(recs)
		testing.expect(t, err == .None && len(recs) == 1 && bytes_equal(recs[0].data, []u8{'c', 'a', 'f', 'e', 0xc3, 0xa9}))
	}
	// Invalid: continuation byte is '(' instead of 80..bf.
	{
		c: Codec
		defer codec_destroy(&c)
		testing.expect(t, codec_init(&c, .Client) == .None)
		stream := []u8{0x01, 0x02, 'a', 0xc3, 0x80, 0x01, '('}
		_, err := run_stream(&c, stream, 64)
		testing.expect(t, err == .UTF8)
	}
	// Invalid: truncated sequence at message end.
	{
		c: Codec
		defer codec_destroy(&c)
		testing.expect(t, codec_init(&c, .Client) == .None)
		stream := []u8{0x81, 0x02, 'a', 0xc3}
		_, err := run_stream(&c, stream, 64)
		testing.expect(t, err == .UTF8)
	}
}

Rejection_Case :: struct {
	name:      string,
	role:      Role,
	data:      []u8,
	want:      Error,
	max_msg:   int,
}

@(test)
test_rejections :: proc(t: ^testing.T) {
	cases := []Rejection_Case {
		// Server must reject unmasked client frames.
		{"server unmasked", .Server, {0x81, 0x05, 'H', 'e', 'l', 'l', 'o'}, .Protocol, 0},
		// Client must reject masked server frames.
		{"client masked", .Client, {0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58}, .Protocol, 0},
		// Reserved bits.
		{"rsv2", .Client, {0xa1, 0x00}, .Protocol, 0},
		{"rsv3", .Client, {0x91, 0x00}, .Protocol, 0},
		{"rsv1 no deflate", .Client, {0xc1, 0x00}, .Protocol, 0},
		{"rsv1 on ping", .Client, {0xc9, 0x00}, .Protocol, 0},
		// Bad opcode 0x3.
		{"bad opcode", .Client, {0x83, 0x00}, .Protocol, 0},
		// Non-canonical length: 126-form for 100 bytes.
		{"noncanonical len", .Client, {0x82, 0x7e, 0x00, 0x64}, .Protocol, 0},
		// 64-bit length with high bit set.
		{"len msb", .Client, {0x82, 0x7f, 0x80, 0, 0, 0, 0, 0, 0, 0}, .Protocol, 0},
		// Fragmented control frame.
		{"fragmented ping", .Client, {0x09, 0x00}, .Protocol, 0},
		// Control frame over 125 bytes (Ping with 126-form length 126).
		{"oversized ping", .Client, {0x89, 0x7e, 0x00, 0x7e}, .Protocol, 0},
		// Continuation with no message in progress.
		{"stray continuation", .Client, {0x80, 0x00}, .Protocol, 0},
		// Close payload of 1 byte.
		{"close len1", .Client, {0x88, 0x01, 0x03}, .Protocol, 0},
		// Close code 1006 (reserved, must never be sent).
		{"close 1006", .Client, {0x88, 0x02, 0x03, 0xee}, .Protocol, 0},
		// Close code 1015.
		{"close 1015", .Client, {0x88, 0x02, 0x03, 0xf7}, .Protocol, 0},
		// Close code 999.
		{"close 999", .Client, {0x88, 0x02, 0x03, 0xe7}, .Protocol, 0},
		// Close code 5000.
		{"close 5000", .Client, {0x88, 0x02, 0x13, 0x88}, .Protocol, 0},
		// Invalid UTF-8 in close reason.
		{"close bad utf8", .Client, {0x88, 0x03, 0x03, 0xe8, 0xff}, .UTF8, 0},
		// Invalid UTF-8 in text.
		{"text bad utf8", .Client, {0x81, 0x01, 0xff}, .UTF8, 0},
		// Overlong UTF-8 (c0 80).
		{"text overlong", .Client, {0x81, 0x02, 0xc0, 0x80}, .UTF8, 0},
		// Message over max_message.
		{"too large", .Client, {0x81, 0x05, 'H', 'e', 'l', 'l', 'o'}, .Too_Large, 4},
	}
	for tc in cases {
		c: Codec
		opts := Options{max_message = tc.max_msg}
		if tc.max_msg == 0 {
			opts = OPTS_DEFAULT
		}
		testing.expect(t, codec_init(&c, tc.role, opts) == .None)
		buf := make([]u8, len(tc.data))
		copy(buf, tc.data)
		_, err := run_stream(&c, buf, 1024)
		testing.expectf(t, err == tc.want, "%s: got %v want %v", tc.name, err, tc.want)
		delete(buf)
		codec_destroy(&c)
	}
	// New data frame while a fragment is in progress.
	{
		c: Codec
		defer codec_destroy(&c)
		testing.expect(t, codec_init(&c, .Client) == .None)
		stream := []u8{0x01, 0x01, 'a', 0x81, 0x01, 'b'}
		_, err := run_stream(&c, stream, 64)
		testing.expect(t, err == .Protocol)
	}
	// RSV1 on a continuation frame (deflate on).
	{
		c: Codec
		defer codec_destroy(&c)
		opts := Options{permessage_deflate = true}
		testing.expect(t, codec_init(&c, .Client, opts) == .None)
		stream := []u8{0x01, 0x01, 'a', 0xc0, 0x00}
		_, err := run_stream(&c, stream, 64)
		testing.expect(t, err == .Protocol)
	}
	// Fragmented message exceeding max_message cumulatively.
	{
		c: Codec
		defer codec_destroy(&c)
		opts := Options{max_message = 8}
		testing.expect(t, codec_init(&c, .Client, opts) == .None)
		stream := []u8{0x01, 0x05, 'H', 'e', 'l', 'l', 'o', 0x80, 0x05, 'w', 'o', 'r', 'l', 'd'}
		_, err := run_stream(&c, stream, 64)
		testing.expect(t, err == .Too_Large)
	}
}

@(test)
test_zero_copy_fast_path :: proc(t: ^testing.T) {
	c: Codec
	defer codec_destroy(&c)
	testing.expect(t, codec_init(&c, .Client) == .None)
	buf := []u8{0x81, 0x05, 'H', 'e', 'l', 'l', 'o', 0x81, 0x02, 'h', 'i'}
	n, ev, err := feed(&c, buf)
	msg, is_msg := ev.(Message)
	testing.expect(t, err == .None && n == 7 && is_msg)
	testing.expect(t, uintptr(raw_data(msg.data)) == uintptr(raw_data(buf)) + 2)
}

@(test)
test_encode_vectors :: proc(t: ^testing.T) {
	// Masked client "Hello" (RFC 6455 §5.7).
	dst: [16]u8
	key := [4]u8{0x37, 0xfa, 0x21, 0x3d}
	n, err := encode_frame(dst[:], .Text, transmute([]u8)string("Hello"), true, true, key)
	want := []u8{0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58}
	testing.expect(t, err == .None && bytes_equal(dst[:n], want))
	// Unmasked server "Hello".
	n2, err2 := encode_frame(dst[:], .Text, transmute([]u8)string("Hello"), true, false, {})
	want2 := []u8{0x81, 0x05, 'H', 'e', 'l', 'l', 'o'}
	testing.expect(t, err2 == .None && bytes_equal(dst[:n2], want2))
	// Close 1000 "bye" unmasked.
	n3, err3 := encode_close(dst[:], 1000, transmute([]u8)string("bye"))
	want3 := []u8{0x88, 0x05, 0x03, 0xe8, 'b', 'y', 'e'}
	testing.expect(t, err3 == .None && bytes_equal(dst[:n3], want3))
	// Invalid close code and invalid UTF-8 reason.
	_, e4 := encode_close(dst[:], 1006, nil)
	testing.expect(t, e4 == .Protocol)
	_, e5 := encode_close(dst[:], 1000, []u8{0xff})
	testing.expect(t, e5 == .UTF8)
	// A zero mask key is valid when masked=true: mask bit set, payload
	// unchanged (XOR with zeros), and a server codec accepts the frame.
	{
		zn, zerr := encode_frame(dst[:], .Text, transmute([]u8)string("Hello"), true, true, {})
		testing.expect(t, zerr == .None && dst[1] & 0x80 != 0 && bytes_equal(dst[6:zn], transmute([]u8)string("Hello")))
		_ = generate_mask_key() // any returned key is valid for masked frames
	}
	// encode_frame header length forms via encode_message_header.
	hdr: [14]u8
	h1, _ := encode_message_header(hdr[:], .Binary, 125, true, false, {}, false)
	testing.expect(t, h1 == 2 && hdr[1] == 125)
	h2, _ := encode_message_header(hdr[:], .Binary, 126, true, false, {}, false)
	testing.expect(t, h2 == 4 && hdr[1] == 126)
	h3, _ := encode_message_header(hdr[:], .Binary, 65536, true, false, {}, false)
	testing.expect(t, h3 == 10 && hdr[1] == 127)
	hm, _ := encode_message_header(hdr[:], .Text, 5, true, false, key, true)
	testing.expect(t, hm == 6 && hdr[1] == 0x85)
	// RSV1 on pong is a protocol error at encode time.
	_, e6 := encode_message_header(hdr[:], .Pong, 0, true, true, {}, false)
	testing.expect(t, e6 == .Protocol)
}

@(test)
test_encode_message_roles :: proc(t: ^testing.T) {
	dst: [64]u8
	key := generate_mask_key()
	// Client codec always masks; a zero key is valid (mask bit set).
	{
		c: Codec
		defer codec_destroy(&c)
		testing.expect(t, codec_init(&c, .Client) == .None)
		n1, e1 := encode_message(&c, dst[:], .Text, transmute([]u8)string("hi"), {})
		testing.expect(t, e1 == .None && dst[1] & 0x80 != 0)
		_ = n1
		n, e2 := encode_message(&c, dst[:], .Text, transmute([]u8)string("hi"), key)
		testing.expect(t, e2 == .None && dst[1] & 0x80 != 0)
		_ = n
		_, e3 := encode_message(&c, dst[:], .Text, []u8{0xff}, key)
		testing.expect(t, e3 == .UTF8)
		_, e4 := encode_message(&c, dst[:], .Text, transmute([]u8)string("hi"), key, true)
		testing.expect(t, e4 == .Invalid_Argument) // deflate not negotiated
	}
	// Server codec never masks; mask_key is ignored.
	{
		c: Codec
		defer codec_destroy(&c)
		testing.expect(t, codec_init(&c, .Server) == .None)
		_, e1 := encode_message(&c, dst[:], .Binary, []u8{1, 2}, key)
		testing.expect(t, e1 == .None && dst[1] & 0x80 == 0)
	}
}

@(test)
test_roundtrip_client_server :: proc(t: ^testing.T) {
	cc: Codec
	sc: Codec
	defer codec_destroy(&cc)
	defer codec_destroy(&sc)
	testing.expect(t, codec_init(&cc, .Client) == .None)
	testing.expect(t, codec_init(&sc, .Server) == .None)
	frame: [256]u8
	key := generate_mask_key()
	n, err := encode_message(&cc, frame[:], .Text, transmute([]u8)string("hello server"), key)
	testing.expect(t, err == .None)
	recs, rerr := run_stream(&sc, frame[:n], 5)
	defer delete_recorded(recs)
	testing.expect(t, rerr == .None && len(recs) == 1 && string(recs[0].data) == "hello server")
	// Server replies unmasked; client accepts.
	n2, err2 := encode_message(&sc, frame[:], .Binary, []u8{9, 8, 7}, {})
	testing.expect(t, err2 == .None)
	recs2, rerr2 := run_stream(&cc, frame[:n2], 5)
	defer delete_recorded(recs2)
	testing.expect(t, rerr2 == .None && len(recs2) == 1 && recs2[0].tag == 1 && bytes_equal(recs2[0].data, []u8{9, 8, 7}))
}

@(test)
test_mask_apply_offsets :: proc(t: ^testing.T) {
	key := [4]u8{0x37, 0xfa, 0x21, 0x3d}
	// Every length (SIMD lanes, word and scalar tails) x key-phase offsets,
	// on an unaligned slice (backing offset 1), against a scalar reference.
	for n in 0 ..= 130 {
		for offset in 0 ..< 8 {
			backing := make([]u8, n + 2)
			data := backing[1:1 + n]
			want := make([]u8, n)
			for i in 0 ..< n {
				data[i] = u8(i * 17 + 3)
				want[i] = data[i] ~ key[(offset + i) & 3]
			}
			mask_apply(data, key, offset)
			testing.expect(t, bytes_equal(data, want))
			mask_apply(data, key, offset) // XOR is its own inverse
			for i in 0 ..< n {
				testing.expect(t, data[i] == u8(i * 17 + 3))
			}
			delete(backing)
			delete(want)
		}
	}
}

@(test)
test_zero_value_codec :: proc(t: ^testing.T) {
	c: Codec
	_, _, err := feed(&c, []u8{0x81, 0x00})
	testing.expect(t, err == .Invalid_Argument)
	codec_destroy(&c) // safe on zero value
	codec_destroy(nil)
}
