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
