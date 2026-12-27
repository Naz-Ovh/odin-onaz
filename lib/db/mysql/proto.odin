package mysql

import "core:compress/deflate"
import zstd "onaz:compress/zstd"
import tls "onaz:crypto/tls"

// Connect_Attr is one client connection attribute sent in the handshake response.
Connect_Attr :: struct {
	key:   string,
	value: string,
}

// Client_Config configures one MySQL/MariaDB connection.
Client_Config :: struct {
	user:                string,
	password:            string,
	database:            string,
	use_tls:             bool,
	quantum_safe:        bool,
	allow_cleartext_auth: bool,
	compress_zlib:       bool,
	compress_zstd:       bool,
	zstd_compression_level: u8,
	multi_statements:    bool,
	multi_results:       bool,
	allow_load_data_local: bool,
	connect_attrs:       []Connect_Attr,
	tls_config:          tls.Client_Config,
	timeout_ms:          i64, // blocking driver: longest wait for one socket read or write; 0 waits forever
}

// Event_Kind identifies what core_feed produced.
Event_Kind :: enum u8 {
	None,
	Need_Flush,
	Need_TLS,
	Ready,
	OK,
	ERR,
	EOF,
	Column_Def,
	Text_Row,
	Binary_Row,
	Prepare_OK,
	Result_Set_End,
}

// OK_Packet is a parsed OK packet.
OK_Packet :: struct {
	affected_rows: u64,
	last_insert_id: u64,
	status_flags:  u16,
	warnings:      u16,
	info:          string,
}

// ERR_Packet is a parsed ERR packet.
ERR_Packet :: struct {
	code:            u16,
	sql_state_marker: u8,
	sql_state:       string,
	message:         string,
}

// Prepare_OK is a parsed COM_STMT_PREPARE OK response.
Prepare_OK :: struct {
	statement_id: u32,
	num_columns:  u16,
	num_params:   u16,
	warnings:     u16,
}

// Event is one core_feed result; slices borrow the input or pending buffer until the next feed.
Event :: struct {
	kind:         Event_Kind,
	ok:           OK_Packet,
	err_packet:   ERR_Packet,
	column:       Column_Def,
	prepare_ok:   Prepare_OK,
	row:          []u8,
	values:       []Value,
	status_flags: u16,
	warnings:     u16,
	local_infile: string,
}

// Core_State is the protocol state machine state.
Core_State :: enum u8 {
	Init,
	Wait_Greeting,
	Wait_TLS,
	Wait_Auth,
	Wait_Public_Key,
	Wait_Result,
	Wait_Result_Columns,
	Wait_Result_Columns_EOF,
	Wait_Result_Rows,
	Wait_Prepare_Response,
	Wait_Prepare_Params,
	Wait_Prepare_Params_EOF,
	Wait_Prepare_Cols,
	Wait_Prepare_Cols_EOF,
	Wait_Command_OK,
	Local_Infile,
	Ready,
	Closed,
	Failed,
}

Row_Mode :: enum u8 {
	Text,
	Binary,
}

Auth_Plugin_Kind :: enum u8 {
	Unknown,
	Native,
	Caching_SHA2,
	Ed25519,
	Clear_Password,
}

// Core is the sans-I/O MySQL/MariaDB protocol state machine; the zero value is valid.
Core :: struct {
	cfg:                    Client_Config,
	state:                  Core_State,
	sequence_id:            u8,
	capabilities:           u32,
	server_capabilities:    u32,
	server_version:         string,
	server_version_buf:     [128]u8,
	auth_plugin:            string,
	auth_plugin_buf:        [64]u8,
	auth_plugin_kind:       Auth_Plugin_Kind,
	scramble:               [64]u8,
	scramble_len:           int,
	compression_mode:       Compression_Mode,
	compression_active:     bool,
	compress_seq:           u8,
	tls_started:            bool,
	tls_handshake_done:     bool,
	tls_active:             bool,
	tls_client:             tls.Client,
	result_mode:            Row_Mode,
	result_col_count:       int,
	col_index:              int,
	columns_inline:         [32]Column_Def,
	columns_spill:          [dynamic]Column_Def,
	values_inline:          [32]Value,
	values_spill:           [dynamic]Value,
	prepare_ok:             Prepare_OK,
	prepare_params:         int,
	prepare_cols:           int,
	prepare_left:           int,
	in_buf:                 [dynamic]u8,
	in_pos:                  int,
	msg_buf:                [dynamic]u8,
	comp_scratch:           [dynamic]u8,
	out_stage:              [dynamic]u8,
	wire_stage:             [dynamic]u8,
	cmd_buf:                [dynamic]u8,
	deflater:               ^deflate.Deflate,
	zstd_encoder:           ^zstd.Encoder,
	zstd_decoder:           ^zstd.Decoder,
}

Greeting_Info :: struct {
	version:      [128]u8,
	version_len:  int,
	caps:         u32,
	scramble:     [64]u8,
	scramble_len: int,
	plugin:       [64]u8,
	plugin_len:   int,
}

// core_init initializes c from cfg; c may be zeroed or previously initialized.
@(require_results)
core_init :: proc(c: ^Core, cfg: Client_Config) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	core_destroy(c)
	c.cfg = cfg
	c.state = .Wait_Greeting
	c.sequence_id = 0
	return .None
}

// core_reset clears session state while keeping the configuration.
core_reset :: proc(c: ^Core) {
	if c == nil {
		return
	}
	cfg := c.cfg
	core_destroy(c)
	c.cfg = cfg
	c.state = .Wait_Greeting
}

// core_destroy frees buffers and clears key material in c.
core_destroy :: proc(c: ^Core) {
	if c == nil {
		return
	}
	if c.tls_started {
		tls.client_reset(&c.tls_client)
	}
	if c.deflater != nil {
		free(c.deflater)
		c.deflater = nil
	}
	core_zstd_destroy(c)
	delete(c.columns_spill)
	delete(c.values_spill)
	delete(c.in_buf)
	delete(c.msg_buf)
	delete(c.comp_scratch)
	delete(c.out_stage)
	delete(c.wire_stage)
	delete(c.cmd_buf)
	c^ = {}
}

// core_server_version returns the copied server version string.
@(require_results)
core_server_version :: proc(c: ^Core) -> string {
	if c == nil || c.server_version == "" {
		return ""
	}
	return string(c.server_version_buf[:len(c.server_version)])
}

// core_auth_plugin returns the current authentication plugin name.
@(require_results)
core_auth_plugin :: proc(c: ^Core) -> string {
	if c == nil || c.auth_plugin == "" {
		return ""
	}
	return string(c.auth_plugin_buf[:len(c.auth_plugin)])
}

// core_columns returns the column metadata of the current/last result set.
@(require_results)
core_columns :: proc(c: ^Core) -> []Column_Def {
	if c == nil || c.result_col_count <= 0 {
		return nil
	}
	if c.result_col_count <= 32 {
		return c.columns_inline[:c.result_col_count]
	}
	if len(c.columns_spill) < c.result_col_count {
		return nil
	}
	return c.columns_spill[:c.result_col_count]
}

@(private)
core_values_for :: proc(c: ^Core, count: int) -> []Value {
	if count <= 32 {
		return c.values_inline[:count]
	}
	if len(c.values_spill) != count {
		resize(&c.values_spill, count)
	}
	return c.values_spill[:count]
}

@(private)
core_columns_for :: proc(c: ^Core, count: int) -> []Column_Def {
	if count <= 32 {
		return c.columns_inline[:count]
	}
	if len(c.columns_spill) < count {
		resize(&c.columns_spill, count)
	}
	return c.columns_spill[:count]
}

@(private)
map_tls_error :: proc(e: tls.Error) -> Error {
	switch e {
	case .None:                      return .None
	case .Need_More_Data:            return .Need_More_Data
	case .Output_Too_Small:          return .Output_Too_Small
	case .Invalid_State:             return .Invalid_State
	case .Invalid_Argument:          return .Invalid_Argument
	case .Handshake_Failed, .Bad_Record, .Record_Overflow, .Bad_MAC, .Unsupported_Version,
	     .Unsupported_Cipher, .Unsupported_Group, .Unsupported_Signature,
	     .Certificate_Verify_Failed, .Alert_Received, .Close_Notify, .Protocol_Violation:
		return .Protocol_Error
	}
	return .Protocol_Error
}

Core_Read :: struct {
	payload:      []u8,
	pending_step: int,
	consumed_net: int,
	send_written: int,
	ev:           Event,
	err:          Error,
	early:        bool,
}

core_read_tls_layered :: proc(
	c: ^Core,
	recv_buf: []u8,
	send_buf: []u8,
	off: ^int,
	r: ^Core_Read,
) -> (stop: bool) {
	tc, tw, tev, terr := tls.client_feed(&c.tls_client, recv_buf, send_buf)
	if terr == .Need_More_Data {
		off^ += tc
		return true
	}
	if terr != .None {
		c.state = .Failed
		r.early = true
		r.consumed_net = off^ + tc
		r.send_written = tw
		r.err = map_tls_error(terr)
		return true
	}
	if tw > 0 {
		r.early = true
		r.consumed_net = off^ + tc
		r.send_written = tw
		r.ev = Event{kind = .Need_Flush}
		return true
	}
	off^ += tc
	if tev.kind == .Need_Flush {
		r.early = true
		r.consumed_net = off^
		r.ev = Event{kind = .Need_Flush}
		return true
	}
	if tev.kind == .Alert || tev.kind == .Close_Notify || tev.kind == .Handshake_Complete {
		c.state = .Failed
		r.early = true
		r.consumed_net = off^
		r.err = .Protocol_Error
		return true
	}
	if tev.kind == .Application_Data {
		append(&c.in_buf, ..tev.data)
		p2, c2, _, e2 := packet_read(c.in_buf[:], c.sequence_id, &c.msg_buf)
		if e2 == .None {
			r.payload = p2
			r.pending_step = c2
			r.consumed_net = off^
			return true
		}
		if e2 != .Need_More_Data {
			c.state = .Failed
			r.early = true
			r.consumed_net = off^
			r.err = e2
			return true
		}
	}
	return false
}

core_read_compression_step :: proc(
	c: ^Core,
	recv_buf: []u8,
	off: ^int,
	r: ^Core_Read,
) -> (stop: bool) {
	if c.compression_mode == .Zstd && c.zstd_decoder == nil {
		if zerr := core_ensure_zstd_decoder(c); zerr != .None {
			c.state = .Failed
			r.early = true
			r.consumed_net = off^
			r.err = zerr
			return true
		}
	}
	fc, fseq, ferr := compressed_frame_read(recv_buf, &c.in_buf, &c.comp_scratch,
		c.compression_mode, c.zstd_decoder)
	if ferr == .Need_More_Data {
		return true
	}
	if ferr != .None {
		c.state = .Failed
		r.early = true
		r.consumed_net = off^
		r.err = ferr
		return true
	}
	if fseq != c.compress_seq {
		c.state = .Failed
		r.early = true
		r.consumed_net = off^
		r.err = .Sequence_Mismatch
		return true
	}
	c.compress_seq += 1
	off^ += fc
	p2, c2, _, e2 := packet_read(c.in_buf[:], c.sequence_id, &c.msg_buf)
	if e2 == .None {
		r.payload = p2
		r.pending_step = c2
		r.consumed_net = off^
		return true
	}
	if e2 != .Need_More_Data {
		c.state = .Failed
		r.early = true
		r.consumed_net = off^
		r.err = e2
		return true
	}
	return false
}

core_read_layered :: proc(c: ^Core, recv_buf: []u8, send_buf: []u8) -> (r: Core_Read) {
	p, c_in, _, perr := packet_read(c.in_buf[:], c.sequence_id, &c.msg_buf)
	if perr == .None {
		r.payload = p
		r.pending_step = c_in
		return
	}
	if perr != .Need_More_Data {
		c.state = .Failed
		r.early = true
		r.err = perr
		return
	}
	off := 0
	for r.payload == nil {
		if off >= len(recv_buf) {
			break
		}
		if c.tls_active {
			if core_read_tls_layered(c, recv_buf[off:], send_buf, &off, &r) {
				break
			}
			continue
		}
		if core_read_compression_step(c, recv_buf[off:], &off, &r) {
			break
		}
	}
	if r.payload == nil && !r.early {
		r.early = true
		r.consumed_net = off
		r.err = .Need_More_Data
	}
	return
}

core_read_payload :: proc(c: ^Core, recv_buf: []u8, send_buf: []u8) -> (r: Core_Read) {
	if c.tls_active || c.compression_active {
		return core_read_layered(c, recv_buf, send_buf)
	}
	p, cdir, _, perr := packet_read(recv_buf, c.sequence_id, &c.msg_buf)
	if perr != .None {
		r.early = true
		r.err = perr
		return
	}
	r.payload = p
	r.consumed_net = cdir
	return
}

core_tls_handshake_feed :: proc(
	c: ^Core,
	recv_buf: []u8,
	send_buf: []u8,
) -> (
	consumed: int,
	send_written: int,
	ev: Event,
	err: Error,
) {
	need := handshake_response_bound(c) + 1024
	if len(send_buf) < need {
		return 0, 0, {}, .Output_Too_Small
	}
	tc, tw, tev, terr := tls.client_feed(&c.tls_client, recv_buf, send_buf)
	if terr == .Need_More_Data {
		return tc, tw, Event{}, .Need_More_Data
	}
	if terr != .None {
		c.state = .Failed
		return tc, tw, Event{}, map_tls_error(terr)
	}
	switch tev.kind {
	case .Need_Flush:
		return tc, tw, Event{kind = .Need_Flush}, .None
	case .Handshake_Complete:
		c.tls_handshake_done = true
		c.tls_active = true
		auth_buf: [512]u8 = ---
		alen, aerr := compute_auth_response(c.auth_plugin_kind, c.cfg.password,
			c.scramble[:c.scramble_len], c.cfg.allow_cleartext_auth, true, auth_buf[:])
		if aerr != .None {
			c.state = .Failed
			return tc, tw, Event{}, aerr
		}
		berr := build_handshake_response(c.cfg, c.capabilities, core_auth_plugin(c),
			auth_buf[:alen], &c.cmd_buf)
		if berr != .None {
			c.state = .Failed
			return tc, tw, Event{}, berr
		}
		resp_w, resp_next, rerr := core_emit_packet(c, send_buf[tw:], c.cmd_buf[:], c.sequence_id)
		if rerr != .None {
			return tc, tw, Event{}, rerr
		}
		c.sequence_id = resp_next
		core_activate_compression(c)
		c.state = .Wait_Auth
		return tc, tw + resp_w, Event{kind = .Need_Flush}, .None
	case .Application_Data, .Alert, .Close_Notify:
		c.state = .Failed
		return tc, tw, Event{}, .Protocol_Error
	case .None:
		return tc, tw, Event{}, .Need_More_Data
	}
	return tc, tw, Event{}, .Protocol_Error
}

// core_feed consumes one server packet from recv_buf and produces one event.
@(require_results)
core_feed :: proc(
	c: ^Core,
	recv_buf: []u8,
	send_buf: []u8,
) -> (
	consumed: int,
	send_written: int,
	ev: Event,
	err: Error,
) {
	if c == nil {
		return 0, 0, {}, .Invalid_Argument
	}
	if c.state == .Closed {
		return 0, 0, {}, .Invalid_State
	}
	if c.in_pos > 0 {
		rem := len(c.in_buf) - c.in_pos
		if rem <= 0 {
			clear(&c.in_buf)
			c.in_pos = 0
		} else {
			copy(c.in_buf[:rem], c.in_buf[c.in_pos:])
			resize(&c.in_buf, rem)
			c.in_pos = 0
		}
	}
	if c.tls_started && !c.tls_handshake_done {
		return core_tls_handshake_feed(c, recv_buf, send_buf)
	}
	layered := c.tls_active || c.compression_active
	read := core_read_payload(c, recv_buf, send_buf)
	if read.early {
		return read.consumed_net, read.send_written, read.ev, read.err
	}
	payload := read.payload
	written := 0
	switch c.state {
	case .Wait_Greeting:
		written, ev, err = handle_greeting(c, payload, send_buf)
	case .Wait_TLS:
		err = .Invalid_State
	case .Wait_Auth:
		written, ev, err = handle_auth(c, payload, send_buf)
	case .Wait_Public_Key:
		written, ev, err = handle_public_key(c, payload, send_buf)
	case .Wait_Command_OK:
		ev, err = handle_command_ok(c, payload)
	case .Wait_Result, .Wait_Result_Columns, .Wait_Result_Columns_EOF, .Wait_Result_Rows:
		ev, err = handle_result(c, payload)
	case .Wait_Prepare_Response, .Wait_Prepare_Params, .Wait_Prepare_Params_EOF,
	     .Wait_Prepare_Cols, .Wait_Prepare_Cols_EOF:
		ev, err = handle_prepare(c, payload)
	case .Local_Infile:
		err = .Invalid_State
	case .Init, .Ready, .Closed, .Failed:
		err = .Invalid_State
	}
	if layered {
		if err != .Output_Too_Small {
			c.in_pos += read.pending_step
		}
		return read.consumed_net, written, ev, err
	}
	if err == .Output_Too_Small {
		return 0, written, ev, err
	}
	return read.consumed_net, written, ev, err
}
