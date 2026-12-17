// Adapted from opaste (clipboard-manager/src/wayland/wire.odin); see README.md.
package wayland

import "core:encoding/endian"

// Size of a message header in bytes.
HEADER_SIZE :: 8
// Maximum outgoing message size.
MESSAGE_MAX :: 4096
// Maximum descriptors in a message.
MESSAGE_FDS_MAX :: 4
// The display object identifier.
DISPLAY_ID :: 1
// First server-allocated object identifier.
SERVER_ID_MIN :: 0xff000000

// Errors produced by the Wayland client.
Wayland_Error :: enum u8 {
	None, // No error.
	No_Display, // Display unavailable.
	Path_Too_Long, // Socket path is too long.
	Connection_Lost, // Peer disconnected.
	Protocol_Error, // Display reported an error.
	Malformed, // Invalid wire data.
	Message_Too_Large, // Message exceeds a buffer.
	Too_Many_Fds, // Descriptor limit exceeded.
	Out_Of_Ids, // Client identifiers exhausted.
	Timed_Out, // Operation timed out.
}

// An outgoing request under construction.
Message :: struct {
	buf:      [MESSAGE_MAX]byte,
	len:      int,
	fds:      [MESSAGE_FDS_MAX]i32,
	fd_count: int,
	err:      Wayland_Error,
}
// A decoded event whose argument views last until the connection reads more input.
Event :: struct {
	object: u32,
	opcode: u16,
	args:   Arg_Reader,
}
// A cursor into an event body; views last until the connection reads more input.
Arg_Reader :: struct {
	body: []byte,
	pos:  int,
}

// Starts a request and reserves its header.
message_begin :: proc(m: ^Message, object: u32, opcode: u16) {
	m^ = {}
	m.len = HEADER_SIZE
	endian.unchecked_put_u32le(m.buf[:4], object)
	endian.unchecked_put_u32le(m.buf[4:8], u32(opcode))
}
// Appends an unsigned integer.
put_uint :: proc(m: ^Message, v: u32) {
	if m.err != .None {
		return
	}
	if m.len > MESSAGE_MAX - 4 {
		m.err = .Message_Too_Large
		return
	}
	endian.unchecked_put_u32le(m.buf[m.len:m.len + 4], v)
	m.len += 4
}
// Appends a signed integer.
put_int :: proc(m: ^Message, v: i32) {
	put_uint(m, u32(v))
}
// Appends an object identifier.
put_object :: proc(m: ^Message, id: u32) {
	put_uint(m, id)
}
// Appends a new object identifier.
put_new_id :: proc(m: ^Message, id: u32) {
	put_uint(m, id)
}
// Appends a non-null string and its padding.
put_string :: proc(m: ^Message, s: string) {
	if m.err != .None {
		return
	}
	if len(s) > MESSAGE_MAX - 5 {
		m.err = .Message_Too_Large
		return
	}
	n := len(s) + 1
	padded := (n + 3) &~ 3
	if padded > MESSAGE_MAX - m.len - 4 {
		m.err = .Message_Too_Large
		return
	}
	put_uint(m, u32(n))
	copy(m.buf[m.len:], transmute([]byte)s)
	for i in len(s) ..< padded {
		m.buf[m.len + i] = 0
	}
	m.len += padded
}
// Appends a null string.
put_null_string :: proc(m: ^Message) {
	put_uint(m, 0)
}
// Appends an array and its padding.
put_array :: proc(m: ^Message, data: []byte) {
	if m.err != .None {
		return
	}
	if len(data) > MESSAGE_MAX {
		m.err = .Message_Too_Large
		return
	}
	padded := (len(data) + 3) &~ 3
	if padded > MESSAGE_MAX - m.len - 4 {
		m.err = .Message_Too_Large
		return
	}
	put_uint(m, u32(len(data)))
	copy(m.buf[m.len:], data)
	for i in len(data) ..< padded {
		m.buf[m.len + i] = 0
	}
	m.len += padded
}
// Transfers ownership when accepted; the caller must close a rejected descriptor.
@(require_results)
put_fd :: proc(m: ^Message, fd: i32) -> (accepted: bool) {
	if m.fd_count == MESSAGE_FDS_MAX {
		m.err = .Too_Many_Fds
		return false
	}
	m.fds[m.fd_count] = fd
	m.fd_count += 1
	return true
}
// Finishes the header and returns the first construction error.
@(require_results)
message_finish :: proc(m: ^Message) -> Wayland_Error {
	if m.err != .None {
		return m.err
	}
	word := endian.unchecked_get_u32le(m.buf[4:8])
	endian.unchecked_put_u32le(m.buf[4:8], word | (u32(m.len) << 16))
	return .None
}
// Decodes and validates a message header.
@(require_results)
decode_header :: proc(buf: []byte) -> (object: u32, opcode: u16, size: int, err: Wayland_Error) {
	if len(buf) < HEADER_SIZE {
		return 0, 0, 0, .Malformed
	}
	word := endian.unchecked_get_u32le(buf[4:8])
	size = int(word >> 16)
	if size < HEADER_SIZE || size % 4 != 0 {
		return 0, 0, 0, .Malformed
	}
	return endian.unchecked_get_u32le(buf[:4]), u16(word & 0xffff), size, .None
}
// Reads an unsigned integer.
@(require_results)
read_uint :: proc(r: ^Arg_Reader) -> (u32, Wayland_Error) {
	if r.pos < 0 || r.pos > len(r.body) || len(r.body) - r.pos < 4 {
		return 0, .Malformed
	}
	v := endian.unchecked_get_u32le(r.body[r.pos:r.pos + 4])
	r.pos += 4
	return v, .None
}
// Reads a signed integer.
@(require_results)
read_int :: proc(r: ^Arg_Reader) -> (i32, Wayland_Error) {
	v, err := read_uint(r)
	return i32(v), err
}
// Reads an object identifier.
@(require_results)
read_object :: proc(r: ^Arg_Reader) -> (u32, Wayland_Error) {
	return read_uint(r)
}
// Reads a new object identifier.
@(require_results)
read_new_id :: proc(r: ^Arg_Reader) -> (u32, Wayland_Error) {
	return read_uint(r)
}
// Reads a string view valid until the connection reads more input.
@(require_results)
read_string :: proc(r: ^Arg_Reader) -> (string, Wayland_Error) {
	n, err := read_uint(r)
	if err != .None {
		return "", err
	}
	if n == 0 {
		return "", .None
	}
	padded := (u64(n) + 3) & ~u64(3)
	if padded > u64(len(r.body) - r.pos) {
		return "", .Malformed
	}
	if r.body[r.pos + int(n) - 1] != 0 {
		return "", .Malformed
	}
	s := string(r.body[r.pos:r.pos + int(n) - 1])
	r.pos += int(padded)
	return s, .None
}
// Reads an array view valid until the connection reads more input.
@(require_results)
read_array :: proc(r: ^Arg_Reader) -> ([]byte, Wayland_Error) {
	n, err := read_uint(r)
	if err != .None {
		return nil, err
	}
	padded := (u64(n) + 3) & ~u64(3)
	if padded > u64(len(r.body) - r.pos) {
		return nil, .Malformed
	}
	data := r.body[r.pos:r.pos + int(n)]
	r.pos += int(padded)
	return data, .None
}
