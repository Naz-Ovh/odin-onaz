// Sans-I/O PostgreSQL frontend/backend protocol 3.0 and 3.2 core.
package postgres

import "core:crypto"
import "core:mem"

// Error is the result of every fallible protocol, pool or driver operation.
Error :: enum {
	None,
	Need_More_Data,
	Output_Too_Small,
	Invalid_State,
	Protocol_Error,
	Unsupported_Server_Version,
	Unsupported_Protocol,
	Auth_Failed,
	Server_Error,
	Copy_In_Progress,
	Pool_Full,
	Pool_Invalid_Handle,
	Pool_Wait_Timeout,
	IO_Error,
	Invalid_Argument,
	Out_Of_Memory,
	Null_Into_Non_Null,
	Integer_Overflow,
	Type_Mismatch,
	Invalid_UTF8,
	Missing_Column,
	Unknown_Column,
	Invalid_Identifier,
	Null_Byte_In_SQL,
	Tx_Not_Active,
	Tx_Already_Active,
	No_Rows,
	Too_Many_Rows,
	Timeout, // the server stayed silent past timeout_ms; the connection is closed
}

// Protocol_Version is the wire protocol version; 3.1 is reserved and never used.
Protocol_Version :: enum u32 {
	V3_0 = 0x00030000,
	V3_2 = 0x00030002,
}

// Format_Code selects text or binary field encoding.
Format_Code :: enum u16 {
	Text   = 0,
	Binary = 1,
}

// Event_Kind identifies what core_feed produced.
Event_Kind :: enum u8 {
	None,
	Need_Flush,
	Ready,
	Row_Description,
	Data_Row,
	Command_Complete,
	Empty_Query,
	Parse_Complete,
	Bind_Complete,
	Close_Complete,
	Parameter_Description,
	No_Data,
	Portal_Suspended,
	Notice,
	Notification,
	Copy_In_Response,
	Copy_Out_Response,
	Copy_Data,
	Copy_Done,
	Server_Error,
}

// Column_Desc describes one RowDescription column; name borrows recv_buf.
Column_Desc :: struct {
	name:          string,
	table_oid:     u32,
	column_attr:   i16,
	type_oid:      u32,
	type_size:     i16,
	type_modifier: i32,
	format:        Format_Code,
}

// Field_View is one borrowed DataRow field valid until the next core_feed.
Field_View :: struct {
	data:    []u8,
	is_null: bool,
	format:  Format_Code,
}

// Event carries one backend message; slices and strings borrow recv_buf or Core.
Event :: struct {
	kind:          Event_Kind,
	ssl_accepted:  bool,
	columns:       []Column_Desc,
	fields:        []Field_View,
	param_oids:    []u32,
	copy_formats:  []Format_Code,
	copy_format:   Format_Code,
	tag:           string,
	name:          string,
	value:         string,
	message:       string,
	severity:      string,
	sqlstate:      string,
	detail:        string,
	hint:          string,
	ready_status:  u8,
	pid:           u32,
	channel:       string,
	payload:       string,
	data:          []u8,
}

// Object_Target selects a prepared statement or portal for Describe/Close.
Object_Target :: enum u8 {
	Statement = 'S',
	Portal    = 'P',
}

// Bind_Param is one Bind parameter value; null uses the -1 length marker.
Bind_Param :: struct {
	data:    []byte,
	is_null: bool,
}

// Startup_Param is an extra startup key/value pair.
Startup_Param :: struct {
	name:  string,
	value: string,
}

// Startup_Config carries borrowed connection settings used during startup/auth.
Startup_Config :: struct {
	user:                  string,
	database:              string,
	password:              string,
	application_name:      string,
	channel_binding_type:  string,
	channel_binding_data:  []byte,
	nonce:                 string,
	extra:                 []Startup_Param,
}

// Core_State is the connection protocol phase.
Core_State :: enum u8 {
	Init,
	Wait_SSL_Response,
	SSL_Negotiated,
	Startup_Sent,
	Ready,
	Copy_In,
	Closed,
	Failed,
}

@(private)
INLINE_LIMIT :: 32
@(private)
MAX_CANCEL_KEY :: 256
@(private)
MAX_BACKEND_MESSAGE :: 64 * 1024 * 1024
// MIN_SERVER_VERSION_NUM is the oldest accepted PostgreSQL server (18.0).
MIN_SERVER_VERSION_NUM :: 180000

// Core is one connection's sans-I/O protocol state; zero value plus core_init is valid.
Core :: struct {
	state:               Core_State,
	protocol_version:    Protocol_Version,
	server_version_num:  int,
	server_version:      string,
	server_version_buf:  [64]u8,
	server_version_len:  int,
	server_version_seen: bool,
	backend_pid:         u32,
	cancel_key:          [MAX_CANCEL_KEY]u8,
	cancel_key_len:      int,
	transaction_status:  u8,
	ssl_accepted:        bool,
	allocator:           mem.Allocator,
	config:              Startup_Config,
	columns:             [INLINE_LIMIT]Column_Desc,
	columns_spill:       []Column_Desc,
	column_count:        int,
	fields:              [INLINE_LIMIT]Field_View,
	fields_spill:        []Field_View,
	field_count:         int,
	param_oids:          [INLINE_LIMIT]u32,
	param_oids_spill:    []u32,
	param_count:         int,
	formats:             [INLINE_LIMIT]Format_Code,
	formats_spill:       []Format_Code,
	format_count:        int,
	scram:               Scram_Client,
}

// core_init resets c and selects the requesting protocol version 3.2.
@(require_results)
core_init :: proc(c: ^Core, allocator := context.allocator) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	core_reset(c)
	c.allocator = allocator
	c.protocol_version = .V3_2
	c.transaction_status = 'I'
	return .None
}

// core_reset frees spills, wipes state and returns c to its initial state.
core_reset :: proc(c: ^Core) {
	if c == nil {
		return
	}
	alloc := _core_alloc(c)
	if c.columns_spill != nil {
		delete(c.columns_spill, alloc)
	}
	if c.fields_spill != nil {
		delete(c.fields_spill, alloc)
	}
	if c.param_oids_spill != nil {
		delete(c.param_oids_spill, alloc)
	}
	if c.formats_spill != nil {
		delete(c.formats_spill, alloc)
	}
	crypto.zero_explicit(c, size_of(Core))
	c.allocator = alloc
	c.protocol_version = .V3_2
	c.state = .Init
	c.transaction_status = 'I'
}

// core_start_ssl_request writes SSLRequest; the server then answers S or N.
@(require_results)
core_start_ssl_request :: proc(c: ^Core, send_buf: []byte) -> (written: int, err: Error) {
	if c == nil {
		return 0, .Invalid_Argument
	}
	if c.state != .Init {
		return 0, .Invalid_State
	}
	if len(send_buf) < 8 {
		return 0, .Output_Too_Small
	}
	_put_u32_be(send_buf, 0, 8)
	_put_u32_be(send_buf, 4, 80877103)
	c.state = .Wait_SSL_Response
	return 8, .None
}

// core_start_startup writes StartupMessage requesting protocol 3.2.
@(require_results)
core_start_startup :: proc(c: ^Core, send_buf: []byte, cfg: Startup_Config) -> (written: int, err: Error) {
	if c == nil {
		return 0, .Invalid_Argument
	}
	if c.state != .Init && c.state != .SSL_Negotiated {
		return 0, .Invalid_State
	}
	if len(cfg.user) == 0 || _has_nul(cfg.user) || _has_nul(cfg.database) ||
	   _has_nul(cfg.application_name) || _has_nul(cfg.password) {
		return 0, .Invalid_Argument
	}
	total := 8 + _cstr_len("user") + _cstr_len(cfg.user) + 1
	if len(cfg.database) > 0 {
		total += _cstr_len("database") + _cstr_len(cfg.database)
	}
	if len(cfg.application_name) > 0 {
		total += _cstr_len("application_name") + _cstr_len(cfg.application_name)
	}
	for p in cfg.extra {
		if len(p.name) == 0 || _has_nul(p.name) || _has_nul(p.value) {
			return 0, .Invalid_Argument
		}
		total += _cstr_len(p.name) + _cstr_len(p.value)
	}
	if i64(total) > i64(max(i32)) {
		return 0, .Invalid_Argument
	}
	if len(send_buf) < total {
		return 0, .Output_Too_Small
	}
	_put_u32_be(send_buf, 0, u32(total))
	_put_u32_be(send_buf, 4, u32(Protocol_Version.V3_2))
	pos := 8
	pos = _put_cstr_at(send_buf, pos, "user")
	pos = _put_cstr_at(send_buf, pos, cfg.user)
	if len(cfg.database) > 0 {
		pos = _put_cstr_at(send_buf, pos, "database")
		pos = _put_cstr_at(send_buf, pos, cfg.database)
	}
	if len(cfg.application_name) > 0 {
		pos = _put_cstr_at(send_buf, pos, "application_name")
		pos = _put_cstr_at(send_buf, pos, cfg.application_name)
	}
	for p in cfg.extra {
		pos = _put_cstr_at(send_buf, pos, p.name)
		pos = _put_cstr_at(send_buf, pos, p.value)
	}
	send_buf[pos] = 0
	pos += 1
	c.protocol_version = .V3_2
	c.config = cfg
	c.state = .Startup_Sent
	return pos, .None
}

// core_feed parses at most one backend message and writes any auth reply to send_buf.
@(require_results)
core_feed :: proc(
	c: ^Core,
	recv_buf: []byte,
	send_buf: []byte,
) -> (
	consumed: int,
	send_written: int,
	ev: Event,
	err: Error,
) {
	if c == nil {
		return 0, 0, {}, .Invalid_Argument
	}
	if c.state == .Failed || c.state == .Closed {
		return 0, 0, {}, .Invalid_State
	}
	if len(recv_buf) == 0 {
		return 0, 0, {}, .Need_More_Data
	}
	switch c.state {
	case .Wait_SSL_Response:
		b := recv_buf[0]
		if b == 'S' || b == 'N' {
			c.ssl_accepted = b == 'S'
			c.state = .SSL_Negotiated
			ev.ssl_accepted = c.ssl_accepted
			return 1, 0, ev, .None
		}
		c.state = .Failed
		return 1, 0, {}, .Protocol_Error
	case .Init, .SSL_Negotiated, .Closed:
		return 0, 0, {}, .Invalid_State
	case .Startup_Sent, .Ready, .Copy_In:
		// framed backend message below
	case .Failed:
		return 0, 0, {}, .Invalid_State
	}
	if len(recv_buf) < 5 {
		return 0, 0, {}, .Need_More_Data
	}
	mtype := recv_buf[0]
	blen, bok := _get_u32_be(recv_buf, 1)
	if !bok || blen < 4 || blen > MAX_BACKEND_MESSAGE {
		c.state = .Failed
		return 0, 0, {}, .Protocol_Error
	}
	total := 1 + int(blen)
	if len(recv_buf) < total {
		return 0, 0, {}, .Need_More_Data
	}
	body := recv_buf[5:total]
	send_written, ev, err = _dispatch_message(c, mtype, body, send_buf)
	if err == .Output_Too_Small {
		return 0, 0, {}, .Output_Too_Small
	}
	if err != .None {
		if err == .Server_Error {
			if c.state == .Startup_Sent {
				c.state = .Failed
			}
		} else {
			c.state = .Failed
		}
		return total, send_written, ev, err
	}
	if ev.kind == .Copy_In_Response {
		c.state = .Copy_In
	} else if ev.kind == .Ready {
		if c.state == .Startup_Sent || c.state == .Copy_In {
			c.state = .Ready
		}
	}
	return total, send_written, ev, .None
}

// --- shared wire helpers ---

@(private)
_core_alloc :: proc(c: ^Core) -> mem.Allocator {
	if c.allocator.procedure != nil {
		return c.allocator
	}
	return context.allocator
}

@(private)
_has_nul :: proc(s: string) -> bool {
	for b in transmute([]byte)s {
		if b == 0 {
			return true
		}
	}
	return false
}

@(private)
_cstr_len :: proc(s: string) -> int {
	return len(s) + 1
}

@(private)
_put_cstr_at :: proc(buf: []byte, pos: int, s: string) -> int {
	copy(buf[pos:], transmute([]byte)s)
	buf[pos + len(s)] = 0
	return pos + len(s) + 1
}

@(private)
_valid_format :: proc(f: Format_Code) -> bool {
	return f == .Text || f == .Binary
}

@(private)
_get_u32_be :: proc(b: []byte, off: int) -> (v: u32, ok: bool) {
	if off < 0 || off + 4 > len(b) {
		return 0, false
	}
	return _get_u32_be_unchecked(b, off), true
}

@(private)
_get_u32_be_unchecked :: proc(b: []byte, off: int) -> u32 {
	return u32(b[off]) << 24 | u32(b[off + 1]) << 16 | u32(b[off + 2]) << 8 | u32(b[off + 3])
}

@(private)
_get_i32_be :: proc(b: []byte, off: int) -> i32 {
	return i32(_get_u32_be_unchecked(b, off))
}

@(private)
_get_i16_be :: proc(b: []byte, off: int) -> i16 {
	return i16(u16(b[off]) << 8 | u16(b[off + 1]))
}

@(private)
_put_u32_be :: proc(b: []byte, off: int, v: u32) {
	b[off] = u8(v >> 24)
	b[off + 1] = u8(v >> 16)
	b[off + 2] = u8(v >> 8)
	b[off + 3] = u8(v)
}

@(private)
put_u32_be_ok :: proc(b: []byte, off: int, v: u32) -> bool {
	if off < 0 || off + 4 > len(b) {
		return false
	}
	_put_u32_be(b, off, v)
	return true
}

@(private)
put_u16_be_ok :: proc(b: []byte, off: int, v: u16) -> bool {
	if off < 0 || off + 2 > len(b) {
		return false
	}
	b[off] = u8(v >> 8)
	b[off + 1] = u8(v)
	return true
}
