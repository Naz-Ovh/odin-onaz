package mysql

import "core:compress/deflate"
import tls "onaz:crypto/tls"

@(private)
encrypt_tls_bytes :: proc(c: ^Core, dst: []u8, plain: []u8) -> (written: int, err: Error) {
	if len(plain) == 0 {
		return 0, .None
	}
	max_plain := tls.MAX_PLAINTEXT_LEN
	records := (len(plain) + max_plain - 1) / max_plain
	bound := len(plain) + records * 22
	if len(dst) < bound {
		return 0, .Output_Too_Small
	}
	pos := 0
	off := 0
	for off < len(plain) {
		chunk := min(len(plain) - off, max_plain)
		n, terr := tls.client_encrypt(&c.tls_client, dst[pos:], plain[off:off + chunk])
		if terr != .None {
			return 0, map_tls_error(terr)
		}
		pos += n
		off += chunk
	}
	return pos, .None
}

@(require_results)
core_emit_packet :: proc(
	c: ^Core,
	dst: []u8,
	payload: []u8,
	start_seq: u8,
) -> (
	written: int,
	next_seq: u8,
	err: Error,
) {
	if c == nil {
		return 0, start_seq, .Invalid_Argument
	}
	if !c.compression_active && !c.tls_active {
		return packet_write(dst, payload, start_seq)
	}
	plain_len := packet_wire_len(len(payload))
	if cap(c.out_stage) < plain_len {
		reserve(&c.out_stage, plain_len)
	}
	resize(&c.out_stage, plain_len)
	_, next, perr := packet_write(c.out_stage[:plain_len], payload, start_seq)
	if perr != .None {
		return 0, start_seq, perr
	}
	if !c.compression_active {
		w, terr := encrypt_tls_bytes(c, dst, c.out_stage[:plain_len])
		if terr != .None {
			return 0, start_seq, terr
		}
		return w, next, .None
	}
	if c.compression_mode == .Zlib && c.deflater == nil {
		c.deflater = new(deflate.Deflate)
		if c.deflater == nil {
			return 0, start_seq, .Out_Of_Memory
		}
	}
	bound := 0
	rem := plain_len
	for {
		chunk := min(rem, MAX_PACKET_PAYLOAD)
		bound += compressed_frame_bound(chunk)
		rem -= chunk
		if chunk < MAX_PACKET_PAYLOAD {
			break
		}
	}
	if cap(c.wire_stage) < bound {
		reserve(&c.wire_stage, bound)
	}
	resize(&c.wire_stage, bound)
	pos := 0
	off := 0
	comp_seq := c.compress_out_seq
	for {
		chunk := min(plain_len - off, MAX_PACKET_PAYLOAD)
		fw, ferr := compressed_frame_write(c.wire_stage[pos:], c.out_stage[off:off + chunk],
			comp_seq, c.compression_mode, c.deflater)
		if ferr != .None {
			return 0, start_seq, ferr
		}
		pos += fw
		off += chunk
		comp_seq += 1
		if chunk < MAX_PACKET_PAYLOAD {
			break
		}
	}
	if !c.tls_active {
		if len(dst) < pos {
			return 0, start_seq, .Output_Too_Small
		}
		copy(dst[:pos], c.wire_stage[:pos])
		c.compress_out_seq = comp_seq
		return pos, next, .None
	}
	w, terr := encrypt_tls_bytes(c, dst, c.wire_stage[:pos])
	if terr != .None {
		return 0, start_seq, terr
	}
	c.compress_out_seq = comp_seq
	return w, next, .None
}

@(private)
core_emit_command :: proc(
	c: ^Core,
	send_buf: []u8,
	payload: []u8,
	next_state: Core_State,
	mode: Row_Mode,
) -> (
	written: int,
	err: Error,
) {
	if c == nil {
		return 0, .Invalid_Argument
	}
	if c.state != .Ready {
		return 0, .Invalid_State
	}
	old_comp := c.compress_out_seq
	c.compress_out_seq = 0
	w, next_seq, e := core_emit_packet(c, send_buf, payload, 0)
	if e != .None {
		c.compress_out_seq = old_comp
		return 0, e
	}
	c.sequence_id = next_seq
	c.compress_in_seq = 0
	c.state = next_state
	c.result_mode = mode
	return w, .None
}

// write_query writes COM_QUERY for sql into send_buf.
@(require_results)
write_query :: proc(c: ^Core, send_buf: []u8, sql: string) -> (written: int, err: Error) {
	if c == nil {
		return 0, .Invalid_Argument
	}
	if c.state != .Ready {
		return 0, .Invalid_State
	}
	clear(&c.cmd_buf)
	buf_put_u8(&c.cmd_buf, 0x03)
	buf_put_bytes(&c.cmd_buf, transmute([]u8)sql)
	return core_emit_command(c, send_buf, c.cmd_buf[:], .Wait_Result, .Text)
}

// write_stmt_prepare writes COM_STMT_PREPARE for sql into send_buf.
@(require_results)
write_stmt_prepare :: proc(c: ^Core, send_buf: []u8, sql: string) -> (written: int, err: Error) {
	if c == nil {
		return 0, .Invalid_Argument
	}
	if c.state != .Ready {
		return 0, .Invalid_State
	}
	clear(&c.cmd_buf)
	buf_put_u8(&c.cmd_buf, 0x16)
	buf_put_bytes(&c.cmd_buf, transmute([]u8)sql)
	return core_emit_command(c, send_buf, c.cmd_buf[:], .Wait_Prepare_Response, .Binary)
}

// write_stmt_execute writes COM_STMT_EXECUTE with binary parameter encoding.
@(require_results)
write_stmt_execute :: proc(
	c: ^Core,
	send_buf: []u8,
	stmt_id: u32,
	params: []Param,
	new_params_bound := true,
) -> (
	written: int,
	err: Error,
) {
	if c == nil {
		return 0, .Invalid_Argument
	}
	if c.state != .Ready {
		return 0, .Invalid_State
	}
	clear(&c.cmd_buf)
	buf_put_u8(&c.cmd_buf, 0x17)
	buf_put_u32_le(&c.cmd_buf, stmt_id)
	buf_put_u8(&c.cmd_buf, 0)
	buf_put_u32_le(&c.cmd_buf, 1)
	if len(params) > 0 {
		bitmap_len := (len(params) + 7) / 8
		bitmap_start := len(c.cmd_buf)
		for _ in 0 ..< bitmap_len {
			buf_put_u8(&c.cmd_buf, 0)
		}
		for p, i in params {
			if p.kind == .Null {
				c.cmd_buf[bitmap_start + i / 8] |= u8(1) << uint(i % 8)
			}
		}
		buf_put_u8(&c.cmd_buf, 1 if new_params_bound else 0)
		if new_params_bound {
			for p in params {
				typ, uflag, ok := binary_param_info(p)
				if !ok {
					return 0, .Invalid_Argument
				}
				buf_put_u8(&c.cmd_buf, u8(typ))
				buf_put_u8(&c.cmd_buf, uflag)
			}
		}
		for p in params {
			if p.kind != .Null {
				buf_put_binary_param(&c.cmd_buf, p)
			}
		}
	}
	return core_emit_command(c, send_buf, c.cmd_buf[:], .Wait_Result, .Binary)
}

// write_stmt_close writes COM_STMT_CLOSE for stmt_id into send_buf.
@(require_results)
write_stmt_close :: proc(c: ^Core, send_buf: []u8, stmt_id: u32) -> (written: int, err: Error) {
	if c == nil {
		return 0, .Invalid_Argument
	}
	if c.state != .Ready {
		return 0, .Invalid_State
	}
	clear(&c.cmd_buf)
	buf_put_u8(&c.cmd_buf, 0x19)
	buf_put_u32_le(&c.cmd_buf, stmt_id)
	return core_emit_command(c, send_buf, c.cmd_buf[:], .Ready, .Binary)
}

// write_stmt_reset writes COM_STMT_RESET for stmt_id into send_buf.
@(require_results)
write_stmt_reset :: proc(c: ^Core, send_buf: []u8, stmt_id: u32) -> (written: int, err: Error) {
	if c == nil {
		return 0, .Invalid_Argument
	}
	if c.state != .Ready {
		return 0, .Invalid_State
	}
	clear(&c.cmd_buf)
	buf_put_u8(&c.cmd_buf, 0x1a)
	buf_put_u32_le(&c.cmd_buf, stmt_id)
	return core_emit_command(c, send_buf, c.cmd_buf[:], .Wait_Command_OK, .Binary)
}

// write_reset_connection writes COM_RESET_CONNECTION into send_buf.
@(require_results)
write_reset_connection :: proc(c: ^Core, send_buf: []u8) -> (written: int, err: Error) {
	if c == nil {
		return 0, .Invalid_Argument
	}
	if c.state != .Ready {
		return 0, .Invalid_State
	}
	clear(&c.cmd_buf)
	buf_put_u8(&c.cmd_buf, 0x1f)
	return core_emit_command(c, send_buf, c.cmd_buf[:], .Wait_Command_OK, .Text)
}

// write_ping writes COM_PING into send_buf.
@(require_results)
write_ping :: proc(c: ^Core, send_buf: []u8) -> (written: int, err: Error) {
	if c == nil {
		return 0, .Invalid_Argument
	}
	if c.state != .Ready {
		return 0, .Invalid_State
	}
	clear(&c.cmd_buf)
	buf_put_u8(&c.cmd_buf, 0x0e)
	return core_emit_command(c, send_buf, c.cmd_buf[:], .Wait_Command_OK, .Text)
}

// write_quit writes COM_QUIT into send_buf and marks the core closed.
@(require_results)
write_quit :: proc(c: ^Core, send_buf: []u8) -> (written: int, err: Error) {
	if c == nil {
		return 0, .Invalid_Argument
	}
	if c.state != .Ready {
		return 0, .Invalid_State
	}
	clear(&c.cmd_buf)
	buf_put_u8(&c.cmd_buf, 0x01)
	return core_emit_command(c, send_buf, c.cmd_buf[:], .Closed, .Text)
}

// write_local_infile_data writes one LOAD DATA LOCAL file-data packet.
@(require_results)
write_local_infile_data :: proc(c: ^Core, send_buf: []u8, data: []u8) -> (written: int, err: Error) {
	if c == nil || c.state != .Local_Infile {
		return 0, .Invalid_State
	}
	w, next_seq, e := core_emit_packet(c, send_buf, data, c.sequence_id)
	if e != .None {
		return 0, e
	}
	c.sequence_id = next_seq
	return w, .None
}

// write_local_infile_end writes the empty LOAD DATA LOCAL terminating packet.
@(require_results)
write_local_infile_end :: proc(c: ^Core, send_buf: []u8) -> (written: int, err: Error) {
	if c == nil || c.state != .Local_Infile {
		return 0, .Invalid_State
	}
	empty: [0]u8 = {}
	w, next_seq, e := core_emit_packet(c, send_buf, empty[:], c.sequence_id)
	if e != .None {
		return 0, e
	}
	c.sequence_id = next_seq
	c.state = .Wait_Result
	return w, .None
}

@(require_results)
core_pending_bytes :: proc(c: ^Core) -> int {
	if c == nil {
		return 0
	}
	return len(c.in_buf) - c.in_pos
}

