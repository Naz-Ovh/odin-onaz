// SSH RFC 4251 binary wire primitives, transport message constants, and
// package-wide transport errors. Every reader borrows slices and allocates
// nothing; every writer writes straight into caller memory.
package ssh

// Error is returned by every fallible proc in the package.
Error :: enum {
	None,
	Need_More_Data,
	Output_Too_Small,
	Invalid_State,
	Protocol_Error,
	Strict_KEX_Violation,
	KEX_Failed,
	Unsupported_Algorithm,
	Bad_Packet_Length,
	Bad_MAC,
	Bad_Signature,
	Invalid_Key,
	Wrong_Passphrase,
	Invalid_Argument,
	Out_Of_Memory,
	Auth_Failed,
	Auth_Partial,
	Channel_Open_Failed,
	Channel_Closed,
	Channel_Full,
	Window_Exceeded,
	Agent_Error,
	IO_Error,
	Host_Key_Rejected,
	Channel_Request_Failed,
}

// Role selects the client or server side of the transport.
Role :: enum u8 {
	Client,
	Server,
}

// SSH transport message numbers (RFC 4253, RFC 5656, OpenSSH extensions).
SSH_MSG_DISCONNECT :: u8(1)
SSH_MSG_IGNORE :: u8(2)
SSH_MSG_UNIMPLEMENTED :: u8(3)
SSH_MSG_DEBUG :: u8(4)
SSH_MSG_SERVICE_REQUEST :: u8(5)
SSH_MSG_SERVICE_ACCEPT :: u8(6)
SSH_MSG_EXT_INFO :: u8(7)
SSH_MSG_KEXINIT :: u8(20)
SSH_MSG_NEWKEYS :: u8(21)
SSH_MSG_KEXDH_INIT :: u8(30)
SSH_MSG_KEXDH_REPLY :: u8(31)
SSH_MSG_KEX_ECDH_INIT :: u8(30)
SSH_MSG_KEX_ECDH_REPLY :: u8(31)

// SSH authentication message numbers (RFC 4252, RFC 4256).
SSH_MSG_USERAUTH_REQUEST :: u8(50)
SSH_MSG_USERAUTH_FAILURE :: u8(51)
SSH_MSG_USERAUTH_SUCCESS :: u8(52)
SSH_MSG_USERAUTH_BANNER :: u8(53)
SSH_MSG_USERAUTH_PK_OK :: u8(60)
SSH_MSG_USERAUTH_INFO_REQUEST :: u8(60)
SSH_MSG_USERAUTH_INFO_RESPONSE :: u8(61)

// SSH connection protocol message numbers (RFC 4254).
SSH_MSG_GLOBAL_REQUEST :: u8(80)
SSH_MSG_REQUEST_SUCCESS :: u8(81)
SSH_MSG_REQUEST_FAILURE :: u8(82)
SSH_MSG_CHANNEL_OPEN :: u8(90)
SSH_MSG_CHANNEL_OPEN_CONFIRMATION :: u8(91)
SSH_MSG_CHANNEL_OPEN_FAILURE :: u8(92)
SSH_MSG_CHANNEL_WINDOW_ADJUST :: u8(93)
SSH_MSG_CHANNEL_DATA :: u8(94)
SSH_MSG_CHANNEL_EXTENDED_DATA :: u8(95)
SSH_MSG_CHANNEL_EOF :: u8(96)
SSH_MSG_CHANNEL_CLOSE :: u8(97)
SSH_MSG_CHANNEL_REQUEST :: u8(98)
SSH_MSG_CHANNEL_SUCCESS :: u8(99)
SSH_MSG_CHANNEL_FAILURE :: u8(100)

// DISCONNECT reason codes (RFC 4253 section 11.1).
SSH_DISCONNECT_HOST_NOT_ALLOWED_TO_CONNECT :: u32(1)
SSH_DISCONNECT_PROTOCOL_ERROR :: u32(2)
SSH_DISCONNECT_KEY_EXCHANGE_FAILED :: u32(3)
SSH_DISCONNECT_MAC_ERROR :: u32(5)
SSH_DISCONNECT_SERVICE_NOT_AVAILABLE :: u32(7)
SSH_DISCONNECT_BY_APPLICATION :: u32(11)

// Wire_Reader parses SSH binary data from a borrowed buffer.
Wire_Reader :: struct {
	data: []u8,
	pos:  int,
}

// Wire_Writer builds SSH binary data in a caller-owned buffer.
Wire_Writer :: struct {
	buf: []u8,
	pos: int,
}

// reader_init points r at data with the cursor at the start.
reader_init :: proc(r: ^Wire_Reader, data: []u8) {
	r.data = data
	r.pos = 0
}

// reader_init_string is reader_init over an immutable string slice.
reader_init_string :: proc(r: ^Wire_Reader, data: string) {
	r.data = transmute([]u8)data
	r.pos = 0
}

// reader_remaining returns the number of unread bytes.
@(require_results)
reader_remaining :: proc(r: ^Wire_Reader) -> int {
	if r.pos < 0 || r.pos > len(r.data) {
		return 0
	}
	return len(r.data) - r.pos
}

// reader_take borrows the next n bytes.
@(require_results)
reader_take :: proc(r: ^Wire_Reader, n: int) -> ([]u8, Error) {
	if n < 0 {
		return nil, .Protocol_Error
	}
	if n > reader_remaining(r) {
		return nil, .Need_More_Data
	}
	out := r.data[r.pos:r.pos + n]
	r.pos += n
	return out, .None
}

// reader_u8 reads one byte.
@(require_results)
reader_u8 :: proc(r: ^Wire_Reader) -> (u8, Error) {
	b, err := reader_take(r, 1)
	if err != .None {
		return 0, err
	}
	return b[0], .None
}

// reader_bool reads an SSH boolean (0 is false, any other byte is true).
@(require_results)
reader_bool :: proc(r: ^Wire_Reader) -> (bool, Error) {
	v, err := reader_u8(r)
	if err != .None {
		return false, err
	}
	return v != 0, .None
}

// reader_u32 reads a big-endian 32-bit unsigned integer.
@(require_results)
reader_u32 :: proc(r: ^Wire_Reader) -> (u32, Error) {
	b, err := reader_take(r, 4)
	if err != .None {
		return 0, err
	}
	return (u32(b[0]) << 24) | (u32(b[1]) << 16) | (u32(b[2]) << 8) | u32(b[3]), .None
}

// reader_u64 reads a big-endian 64-bit unsigned integer.
@(require_results)
reader_u64 :: proc(r: ^Wire_Reader) -> (u64, Error) {
	b, err := reader_take(r, 8)
	if err != .None {
		return 0, err
	}
	return (u64(b[0]) << 56) | (u64(b[1]) << 48) | (u64(b[2]) << 40) | (u64(b[3]) << 32) |
		(u64(b[4]) << 24) | (u64(b[5]) << 16) | (u64(b[6]) << 8) | u64(b[7]), .None
}

// reader_string borrows an SSH string.
@(require_results)
reader_string :: proc(r: ^Wire_Reader) -> ([]u8, Error) {
	n, err := reader_u32(r)
	if err != .None {
		return nil, err
	}
	if int(n) < 0 || u64(n) > u64(reader_remaining(r)) {
		return nil, .Need_More_Data
	}
	return reader_take(r, int(n))
}

// reader_name_list borrows an SSH name-list after checking its syntax.
@(require_results)
reader_name_list :: proc(r: ^Wire_Reader) -> ([]u8, Error) {
	list, err := reader_string(r)
	if err != .None {
		return nil, err
	}
	if !name_list_valid(list) {
		r.pos -= len(list) + 4
		return nil, .Protocol_Error
	}
	return list, .None
}

// reader_mpint borrows a canonical non-negative mpint magnitude (leading zero
// stripped, length prefix removed). Negative and redundant encodings fail.
@(require_results)
reader_mpint :: proc(r: ^Wire_Reader) -> ([]u8, Error) {
	v, err := reader_string(r)
	if err != .None {
		return nil, err
	}
	if len(v) == 0 {
		return v, .None
	}
	if v[0] & 0x80 != 0 {
		return nil, .Protocol_Error
	}
	if v[0] == 0 {
		if len(v) == 1 || v[1] & 0x80 == 0 {
			return nil, .Protocol_Error
		}
		return v[1:], .None
	}
	return v, .None
}

// reader_expect_end fails if unread bytes remain.
@(require_results)
reader_expect_end :: proc(r: ^Wire_Reader) -> Error {
	if reader_remaining(r) != 0 {
		return .Protocol_Error
	}
	return .None
}

// writer_init points w at buf with the cursor at the start.
writer_init :: proc(w: ^Wire_Writer, buf: []u8) {
	w.buf = buf
	w.pos = 0
}

// writer_len returns the number of bytes written so far.
@(require_results)
writer_len :: proc(w: ^Wire_Writer) -> int {
	if w.pos < 0 || w.pos > len(w.buf) {
		return 0
	}
	return w.pos
}

// writer_reserve checks capacity for n more bytes.
@(require_results)
writer_reserve :: proc(w: ^Wire_Writer, n: int) -> Error {
	if n < 0 {
		return .Invalid_Argument
	}
	if w.pos < 0 || w.pos > len(w.buf) || n > len(w.buf) - w.pos {
		return .Output_Too_Small
	}
	return .None
}

// writer_u8 writes one byte.
@(require_results)
writer_u8 :: proc(w: ^Wire_Writer, v: u8) -> Error {
	err := writer_reserve(w, 1)
	if err != .None {
		return err
	}
	w.buf[w.pos] = v
	w.pos += 1
	return .None
}

// writer_bool writes an SSH boolean.
@(require_results)
writer_bool :: proc(w: ^Wire_Writer, v: bool) -> Error {
	return writer_u8(w, 1 if v else 0)
}

// writer_u32 writes a big-endian 32-bit unsigned integer.
@(require_results)
writer_u32 :: proc(w: ^Wire_Writer, v: u32) -> Error {
	err := writer_reserve(w, 4)
	if err != .None {
		return err
	}
	w.buf[w.pos] = u8(v >> 24)
	w.buf[w.pos + 1] = u8(v >> 16)
	w.buf[w.pos + 2] = u8(v >> 8)
	w.buf[w.pos + 3] = u8(v)
	w.pos += 4
	return .None
}

// writer_u64 writes a big-endian 64-bit unsigned integer.
@(require_results)
writer_u64 :: proc(w: ^Wire_Writer, v: u64) -> Error {
	err := writer_reserve(w, 8)
	if err != .None {
		return err
	}
	w.buf[w.pos] = u8(v >> 56)
	w.buf[w.pos + 1] = u8(v >> 48)
	w.buf[w.pos + 2] = u8(v >> 40)
	w.buf[w.pos + 3] = u8(v >> 32)
	w.buf[w.pos + 4] = u8(v >> 24)
	w.buf[w.pos + 5] = u8(v >> 16)
	w.buf[w.pos + 6] = u8(v >> 8)
	w.buf[w.pos + 7] = u8(v)
	w.pos += 8
	return .None
}

// writer_bytes writes raw bytes without a length prefix.
@(require_results)
writer_bytes :: proc(w: ^Wire_Writer, data: []u8) -> Error {
	err := writer_reserve(w, len(data))
	if err != .None {
		return err
	}
	copy(w.buf[w.pos:w.pos + len(data)], data)
	w.pos += len(data)
	return .None
}

// writer_string writes an SSH string (uint32 length plus bytes).
@(require_results)
writer_string :: proc(w: ^Wire_Writer, data: []u8) -> Error {
	if u64(len(data)) > 0xffffffff {
		return .Invalid_Argument
	}
	err := writer_reserve(w, 4 + len(data))
	if err != .None {
		return err
	}
	err = writer_u32(w, u32(len(data)))
	if err != .None {
		return err
	}
	return writer_bytes(w, data)
}

// writer_string_str writes an immutable string as an SSH string.
@(require_results)
writer_string_str :: proc(w: ^Wire_Writer, s: string) -> Error {
	return writer_string(w, transmute([]u8)s)
}

// writer_name_list validates and writes an SSH name-list.
@(require_results)
writer_name_list :: proc(w: ^Wire_Writer, list: []u8) -> Error {
	if !name_list_valid(list) {
		return .Invalid_Argument
	}
	return writer_string(w, list)
}

// writer_name_list_str validates and writes an immutable SSH name-list.
@(require_results)
writer_name_list_str :: proc(w: ^Wire_Writer, s: string) -> Error {
	return writer_name_list(w, transmute([]u8)s)
}

// mpint_size returns the encoded size of a non-negative mpint for magnitude mag.
@(require_results)
mpint_size :: proc(mag: []u8) -> int {
	i := 0
	for i < len(mag) && mag[i] == 0 {
		i += 1
	}
	if i == len(mag) {
		return 4
	}
	n := len(mag) - i
	if mag[i] & 0x80 != 0 {
		n += 1
	}
	return 4 + n
}

// writer_mpint writes a canonical non-negative mpint from big-endian magnitude.
@(require_results)
writer_mpint :: proc(w: ^Wire_Writer, mag: []u8) -> Error {
	i := 0
	for i < len(mag) && mag[i] == 0 {
		i += 1
	}
	if i == len(mag) {
		return writer_u32(w, 0)
	}
	body := mag[i:]
	n := len(body)
	prefix := body[0] & 0x80 != 0
	total := 4 + n + (1 if prefix else 0)
	err := writer_reserve(w, total)
	if err != .None {
		return err
	}
	err = writer_u32(w, u32(n + (1 if prefix else 0)))
	if err != .None {
		return err
	}
	if prefix {
		err = writer_u8(w, 0)
		if err != .None {
			return err
		}
	}
	return writer_bytes(w, body)
}

// writer_mpint_raw_bytes writes a non-negative mpint whose magnitude is an
// unsigned big-endian byte string with no leading zero trimming.
@(require_results)
writer_mpint_raw_bytes :: proc(w: ^Wire_Writer, mag: []u8) -> Error {
	return writer_mpint(w, mag)
}

// name_list_valid checks the RFC 4251 name-list grammar.
@(require_results)
name_list_valid :: proc(list: []u8) -> bool {
	if len(list) == 0 {
		return true
	}
	start := 0
	for i in 0 ..< len(list) {
		c := list[i]
		if c == ',' {
			if i == start {
				return false
			}
			start = i + 1
			continue
		}
		if c < 0x21 || c > 0x7e {
			return false
		}
	}
	return start < len(list)
}
