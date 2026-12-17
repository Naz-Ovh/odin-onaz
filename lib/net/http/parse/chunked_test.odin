package parse

import "core:strings"
import "core:testing"

@(test)
test_chunked_basic_and_splits :: proc(t: ^testing.T) {
	cases := []struct {
		encoded: string,
		decoded: string,
		leftover: int,
	}{
		{"b\r\nhello world\r\n0\r\n", "hello world", 0},
		{"6\r\nhello \r\n5\r\nworld\r\n0\r\n", "hello world", 0},
		{"6;comment=hi\r\nhello \r\n5\r\nworld\r\n0\r\n", "hello world", 0},
		{"6 ; comment\r\nhello \r\n5\r\nworld\r\n0\r\n", "hello world", 0},
		{"6\r\nhello \r\n5\r\nworld\r\n0\r\na: b\r\nc: d\r\n\r\n", "hello world", len("a: b\r\nc: d\r\n\r\n")},
	}
	for tc in cases {
		dec: Chunked_Decoder
		buf := make([]byte, len(tc.encoded))
		defer delete(buf)
		copy(buf, tc.encoded)
		decoded, leftover, st := decode_chunked(&dec, buf)
		testing.expect_value(t, st, Status.Complete)
		testing.expect_value(t, decoded, len(tc.decoded))
		testing.expect_value(t, string(buf[:decoded]), tc.decoded)
		testing.expect_value(t, leftover, tc.leftover)
		testing.expect_value(t, string(buf[decoded:decoded + leftover]), tc.encoded[len(tc.encoded) - tc.leftover:])

		// Per-byte feeding (like pico test_chunked_per_byte).
		dec = {}
		out := make([dynamic]byte, 0, len(tc.decoded), context.temp_allocator)
		head_len := len(tc.encoded) - tc.leftover
		one := make([]byte, 1)
		defer delete(one)
		for i in 0 ..< head_len - 1 {
			one[0] = tc.encoded[i]
			d, _, s := decode_chunked(&dec, one)
			testing.expect_value(t, s, Status.Incomplete)
			for k in 0 ..< d {
				append(&out, one[k])
			}
		}
		rest := make([]byte, len(tc.encoded) - (head_len - 1))
		defer delete(rest)
		copy(rest, tc.encoded[head_len - 1:])
		d, l, s := decode_chunked(&dec, rest)
		testing.expect_value(t, s, Status.Complete)
		for k in 0 ..< d {
			append(&out, rest[k])
		}
		testing.expect_value(t, string(out[:]), tc.decoded)
		testing.expect_value(t, l, tc.leftover)
	}
}

@(test)
test_chunked_invalid :: proc(t: ^testing.T) {
	bad := []string{
		"z\r\nabcdefg",
		"1x\r\na\r\n0\r\n",
		"6\nhello \r\n5\r\nworld\r\n0\r\n",
		"6\r\nhello \n5\r\nworld\r\n0\r\n",
		"6\r\nhello \r\n5\r\nworld\n0\r\n",
		"6\r\nhello \r\n5\r\nworld\r\n0\n",
		"6\rX\nhello \n5\r\nworld\r\n0\r\n",
	}
	for s in bad {
		dec: Chunked_Decoder
		buf := make([]byte, len(s))
		defer delete(buf)
		copy(buf, s)
		_, _, st := decode_chunked(&dec, buf)
		testing.expect_value(t, st, Status.Invalid)
	}
	// 17 hex digits overflow.
	dec: Chunked_Decoder
	overflow := "6\r\nhello \r\nfffffffffffffffff\r\nabcdefg"
	buf2 := make([]byte, len(overflow))
	defer delete(buf2)
	copy(buf2, overflow)
	_, _, st := decode_chunked(&dec, buf2)
	testing.expect_value(t, st, Status.Invalid)
}

@(test)
test_chunked_consume_trailer :: proc(t: ^testing.T) {
	dec: Chunked_Decoder
	dec.consume_trailer = true
	enc := "6\r\nhello \r\n5\r\nworld\r\n0\r\n"
	buf := make([]byte, len(enc))
	defer delete(buf)
	copy(buf, enc)
	decoded, leftover, st := decode_chunked(&dec, buf)
	testing.expect_value(t, st, Status.Incomplete)
	_ = decoded
	_ = leftover

	for tc in ([]struct{ enc, dec: string }{
		{"b\r\nhello world\r\n0\r\n\r\n", "hello world"},
		{"6\r\nhello \r\n5\r\nworld\r\n0\r\na: b\r\nc: d\r\n\r\n", "hello world"},
		{"b\r\nhello world\r\n0\r\n\n", "hello world"},
		{"6\r\nhello \r\n5\r\nworld\r\n0\r\na: b\nc: d\n\n", "hello world"},
	}) {
		dec = {}
		dec.consume_trailer = true
		b := make([]byte, len(tc.enc))
		defer delete(b)
		copy(b, tc.enc)
		d, l, s := decode_chunked(&dec, b)
		testing.expect_value(t, s, Status.Complete)
		testing.expect_value(t, d, len(tc.dec))
		testing.expect_value(t, string(b[:d]), tc.dec)
		testing.expect_value(t, l, 0)
	}
}

@(test)
test_chunked_leftover :: proc(t: ^testing.T) {
	dec: Chunked_Decoder
	dec.consume_trailer = true
	next := "GET / HTTP/1.1\r\n\r\n"
	enc := strings.concatenate([]string{"5\r\nabcde\r\n0\r\n\r\n", next}, context.temp_allocator)
	buf := make([]byte, len(enc))
	defer delete(buf)
	copy(buf, enc)
	d, l, st := decode_chunked(&dec, buf)
	testing.expect_value(t, st, Status.Complete)
	testing.expect_value(t, d, 5)
	testing.expect_value(t, string(buf[:d]), "abcde")
	testing.expect_value(t, l, len(next))
	testing.expect_value(t, string(buf[d:d + l]), next)
}

do_overhead :: proc(chunk_len: int, chunk_count: int, extra: string) -> Status {
	dec: Chunked_Decoder
	buf: [1024]byte
	res: Status = .Incomplete
	for _ in 0 ..< chunk_count {
		header := strings_header(chunk_len, extra)
		copy(buf[:], header)
		_, _, st := decode_chunked(&dec, buf[:len(header)])
		if st != .Incomplete {
			return st
		}
		for j in 0 ..< chunk_len {
			buf[j] = 'A'
		}
		d, _, st2 := decode_chunked(&dec, buf[:chunk_len])
		if st2 != .Incomplete || d != chunk_len {
			return st2
		}
		buf[0] = '\r'
		buf[1] = '\n'
		_, _, st3 := decode_chunked(&dec, buf[:2])
		if st3 != .Incomplete {
			return st3
		}
	}
	end := "0\r\n\r\n"
	copy(buf[:], end)
	_, _, res = decode_chunked(&dec, buf[:len(end)])
	return res
}

strings_header :: proc(chunk_len: int, extra: string) -> string {
	hex := "0123456789abcdef"
	// only used by the overhead test with small positive values
	b := make([dynamic]byte, 0, 64, context.temp_allocator)
	v := chunk_len
	digits: [16]byte
	n := 0
	for v > 0 {
		digits[n] = hex[v % 16]
		n += 1
		v /= 16
	}
	for i := n - 1; i >= 0; i -= 1 {
		append(&b, digits[i])
	}
	for i in 0 ..< len(extra) {
		append(&b, extra[i])
	}
	append(&b, '\r', '\n')
	return string(b[:])
}

@(test)
test_chunked_overhead_guard :: proc(t: ^testing.T) {
	// Pico's overhead tests are large; use scaled equivalents that cross
	// the 100 KB overhead threshold and the 1/4 data ratio.
	d1: Chunked_Decoder
	_ = d1
	testing.expect_value(t, do_overhead(100, 1100, ""), Status.Complete)
	testing.expect_value(t, do_overhead(1, 200000, ""), Status.Invalid)
	testing.expect_value(t, do_overhead(10, 12000, "; large=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"), Status.Invalid)
}

@(private)
fuzz_put :: proc(dst: []byte, at: ^int, s: string) {
	for i in 0 ..< len(s) {
		dst[at^] = s[i]
		at^ += 1
	}
}

@(private)
fuzz_put_hex :: proc(dst: []byte, at: ^int, v: int, upper: bool) {
	digits := "0123456789abcdef"
	if upper {
		digits = "0123456789ABCDEF"
	}
	tmp: [16]byte
	n := 0
	x := v
	for {
		tmp[n] = digits[x % 16]
		n += 1
		x /= 16
		if x == 0 {
			break
		}
	}
	for i := n - 1; i >= 0; i -= 1 {
		dst[at^] = tmp[i]
		at^ += 1
	}
}

@(test)
test_fuzz_chunked_incremental_vs_oneshot :: proc(t: ^testing.T) {
	rng := Fuzz_Rng{state = 0xD1B5_4A32_D192_ED03}
	enc_buf: [1024]byte
	payload: [512]byte
	scratch: [1024]byte
	piece: [32]byte
	out_buf: [512]byte
	data_alpha := "abcdefghijklmnopqrstuvwxyz0123456789"
	for _ in 0 ..< 180 {
		enc_len := 0
		payload_len := 0
		chunk_count := 1 + int(fuzz_next(&rng) % 6)
		for _ in 0 ..< chunk_count {
			chunk_len := 1 + int(fuzz_next(&rng) % 24)
			upper := (fuzz_next(&rng) & 1) != 0
			fuzz_put_hex(enc_buf[:], &enc_len, chunk_len, upper)
			if fuzz_next(&rng) % 5 == 0 {
				if fuzz_next(&rng) % 2 == 0 {
					fuzz_put(enc_buf[:], &enc_len, " ; ext=1")
				} else {
					fuzz_put(enc_buf[:], &enc_len, ";x")
				}
			}
			fuzz_put(enc_buf[:], &enc_len, "\r\n")
			for _ in 0 ..< chunk_len {
				b := data_alpha[int(fuzz_next(&rng) % u64(len(data_alpha)))]
				payload[payload_len] = b
				payload_len += 1
				enc_buf[enc_len] = b
				enc_len += 1
			}
			fuzz_put(enc_buf[:], &enc_len, "\r\n")
		}
		fuzz_put(enc_buf[:], &enc_len, "0\r\n")
		body_end := enc_len
		consume := (fuzz_next(&rng) & 1) == 0
		if consume {
			trailers := 1 + int(fuzz_next(&rng) % 3)
			for _ in 0 ..< trailers {
				fuzz_put(enc_buf[:], &enc_len, "X-T: v\r\n")
			}
			fuzz_put(enc_buf[:], &enc_len, "\r\n")
		} else {
			if fuzz_next(&rng) % 2 == 0 {
				fuzz_put(enc_buf[:], &enc_len, "X-T: v\r\n\r\n")
			}
		}
		trailing_len := 1 + int(fuzz_next(&rng) % 5)
		for _ in 0 ..< trailing_len {
			enc_buf[enc_len] = byte('A' + fuzz_next(&rng) % 26)
			enc_len += 1
		}
		enc := enc_buf[:enc_len]

		copy(scratch[:enc_len], enc)
		dec: Chunked_Decoder
		dec.consume_trailer = consume
		od, ol, ost := decode_chunked(&dec, scratch[:enc_len])
		testing.expect_value(t, ost, Status.Complete)
		testing.expect_value(t, od, payload_len)
		for i in 0 ..< payload_len {
			testing.expect_value(t, scratch[i], payload[i])
		}
		expected_leftover := enc_len - body_end
		if consume {
			expected_leftover = trailing_len
		}
		testing.expect_value(t, ol, expected_leftover)

		dec2: Chunked_Decoder
		dec2.consume_trailer = consume
		out_len := 0
		leftover_total := 0
		pos := 0
		final_status: Status = .Incomplete
		for pos < enc_len {
			step := 1 + int(fuzz_next(&rng) % 7)
			if pos + step > enc_len { step = enc_len - pos }
			copy(piece[:step], enc[pos:pos + step])
			d, l, st := decode_chunked(&dec2, piece[:step])
			testing.expect(t, st == .Complete || st == .Incomplete, "unexpected chunked status")
			for i in 0 ..< d {
				out_buf[out_len] = piece[i]
				out_len += 1
			}
			if st == .Complete {
				leftover_total += l
				final_status = .Complete
			}
			pos += step
		}
		testing.expect_value(t, final_status, Status.Complete)
		testing.expect_value(t, out_len, payload_len)
		for i in 0 ..< payload_len {
			testing.expect_value(t, out_buf[i], payload[i])
		}
		testing.expect_value(t, leftover_total, ol)
	}
	// Random byte streams must never crash and must report a valid status.
	rand_alpha := "0123456789abcdefABCDEF\r\n; \txyz"
	for _ in 0 ..< 250 {
		n := int(fuzz_next(&rng) % 90)
		for i in 0 ..< n {
			scratch[i] = rand_alpha[int(fuzz_next(&rng) % u64(len(rand_alpha)))]
		}
		dec: Chunked_Decoder
		dec.consume_trailer = (fuzz_next(&rng) & 1) == 0
		_, _, st := decode_chunked(&dec, scratch[:n])
		testing.expect(t, st == .Complete || st == .Incomplete || st == .Invalid, "bad random chunked status")
	}
}
