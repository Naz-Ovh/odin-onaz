// Adapted from opaste (clipboard-manager/src/wayland/wire_test.odin); see README.md.
#+private
package wayland

import "core:encoding/endian"
import "core:testing"

// Checks headers, strings, arrays, and malformed input.
@(test)
test_wire :: proc(t: ^testing.T) {
	strings := [5]string{"", "a", "abc", "abcd", "abcde"}
	for s in strings {
		m: Message
		message_begin(&m, 7, 3)
		put_string(&m, s)
		testing.expect_value(t, message_finish(&m), .None)
		object, opcode, size, err := decode_header(m.buf[:m.len])
		testing.expect_value(t, err, .None)
		testing.expect_value(t, object, 7)
		testing.expect_value(t, opcode, 3)
		testing.expect_value(t, size, 12 + ((len(s) + 4) &~ 3))
		testing.expect_value(t, endian.unchecked_get_u32le(m.buf[8:12]), u32(len(s) + 1))
		for i in 0 ..< len(s) {
			testing.expect_value(t, m.buf[12 + i], s[i])
		}
		for i in 12 + len(s) ..< m.len {
			testing.expect_value(t, m.buf[i], 0)
		}
		r := Arg_Reader {
			body = m.buf[8:m.len],
		}
		decoded, read_err := read_string(&r)
		testing.expect_value(t, read_err, .None)
		testing.expect_value(t, decoded, s)
	}
	m: Message
	message_begin(&m, 2, 0)
	put_null_string(&m)
	put_array(&m, []byte{1, 2, 3})
	r := Arg_Reader {
		body = m.buf[8:m.len],
	}
	s, e := read_string(&r)
	testing.expect_value(t, s, "")
	testing.expect_value(t, e, .None)
	a, ae := read_array(&r)
	testing.expect_value(t, ae, .None)
	testing.expect_value(t, len(a), 3)
	testing.expect_value(t, a[2], 3)
	_, e = read_uint(&r)
	testing.expect_value(t, e, .Malformed)
	bad := [8]byte{1, 0, 0, 0, 65, 0, 0, 0}
	r = {
		body = bad[:],
	}
	_, e = read_string(&r)
	testing.expect_value(t, e, .Malformed)
	sizes := [3]int{4, 6, 10}
	for size in sizes {
		header: [8]byte
		endian.unchecked_put_u32le(header[4:], u32(size) << 16)
		length := 8
		if size == 4 {
			length = 4
		}
		_, _, _, he := decode_header(header[:length])
		testing.expect_value(t, he, .Malformed)
	}
}
// Checks sticky message overflow and descriptor limits.
@(test)
test_limits :: proc(t: ^testing.T) {
	m: Message
	message_begin(&m, 2, 0)
	data: [MESSAGE_MAX]byte
	put_array(&m, data[:])
	put_uint(&m, 1)
	testing.expect_value(t, message_finish(&m), .Message_Too_Large)
	testing.expect_value(t, m.len, HEADER_SIZE)
	testing.expect(t, put_fd(&m, 0))
	testing.expect_value(t, m.fd_count, 1)
	testing.expect_value(t, m.err, .Message_Too_Large)
	message_begin(&m, 2, 0)
	for i in 0 ..< 5 {
		testing.expect_value(t, put_fd(&m, i32(i)), i < 4)
	}
	testing.expect_value(t, message_finish(&m), .Too_Many_Fds)
}
