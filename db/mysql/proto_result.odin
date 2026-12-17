package mysql

@(private)
handle_result :: proc(c: ^Core, payload: []u8) -> (ev: Event, err: Error) {
	if len(payload) == 0 {
		return {}, .Protocol_Error
	}
	next_in := c.sequence_id + 1
	#partial switch c.state {
	case .Wait_Result:
		switch payload[0] {
		case 0x00:
			ok_pkt, ok := parse_ok_packet(payload)
			if !ok {
				return {}, .Protocol_Error
			}
			more := (ok_pkt.status_flags & SERVER_MORE_RESULTS_EXISTS) != 0 &&
				(c.cfg.multi_results || c.cfg.multi_statements)
			if more {
				c.sequence_id = next_in
				c.state = .Wait_Result
			} else {
				c.sequence_id = 0
				c.state = .Ready
			}
			return Event{kind = .OK, ok = ok_pkt, status_flags = ok_pkt.status_flags, warnings = ok_pkt.warnings}, .None
		case 0xff:
			ep, ok := parse_err_packet(payload)
			if !ok {
				return {}, .Protocol_Error
			}
			c.sequence_id = 0
			c.state = .Ready
			return Event{kind = .ERR, err_packet = ep}, .Server_Error
		case 0xfb:
			if !c.cfg.allow_load_data_local {
				c.state = .Failed
				return {}, .Local_Infile_Disabled
			}
			filename := payload[1:]
			if len(filename) > 0 && filename[len(filename) - 1] == 0 {
				filename = filename[:len(filename) - 1]
			}
			c.sequence_id = next_in
			c.state = .Local_Infile
			return Event{kind = .None, local_infile = string(filename)}, .None
		case:
			count, n, ok := read_lenenc_int(payload)
			if !ok || count == 0 || count > 4096 || n > len(payload) {
				return {}, .Protocol_Error
			}
			c.result_col_count = int(count)
			c.col_index = 0
			if c.result_col_count > 32 {
				resize(&c.columns_spill, c.result_col_count)
			}
			c.sequence_id = next_in
			c.state = .Wait_Result_Columns
			return Event{kind = .None}, .None
		}
	case .Wait_Result_Columns:
		if payload[0] == 0xff {
			ep, ok := parse_err_packet(payload)
			if !ok { return {}, .Protocol_Error }
			c.sequence_id = 0
			c.state = .Ready
			return Event{kind = .ERR, err_packet = ep}, .Server_Error
		}
		col, ok := parse_column_def(payload)
		if !ok {
			return {}, .Protocol_Error
		}
		if c.col_index >= c.result_col_count {
			return {}, .Protocol_Error
		}
		cols := core_columns_for(c, c.result_col_count)
		stored := col
		stored.catalog = ""
		stored.schema = ""
		stored.table = ""
		stored.org_table = ""
		stored.name = ""
		stored.org_name = ""
		cols[c.col_index] = stored
		c.col_index += 1
		if c.col_index >= c.result_col_count {
			c.state = .Wait_Result_Columns_EOF
		}
		c.sequence_id = next_in
		return Event{kind = .Column_Def, column = col}, .None
	case .Wait_Result_Columns_EOF:
		if payload[0] == 0xff {
			ep, ok := parse_err_packet(payload)
			if !ok { return {}, .Protocol_Error }
			c.sequence_id = 0
			c.state = .Ready
			return Event{kind = .ERR, err_packet = ep}, .Server_Error
		}
		warnings, status: u16
		valid: bool
		if is_eof_packet(payload) {
			warnings, status, valid = parse_eof_packet(payload)
		} else if payload[0] == 0x00 {
			ok_pkt, ok := parse_ok_packet(payload)
			warnings = ok_pkt.warnings
			status = ok_pkt.status_flags
			valid = ok
		}
		if !valid {
			return {}, .Protocol_Error
		}
		c.sequence_id = next_in
		c.state = .Wait_Result_Rows
		return Event{kind = .EOF, warnings = warnings, status_flags = status}, .None
	case .Wait_Result_Rows:
		if is_eof_packet(payload) {
			warnings, status, ok := parse_eof_packet(payload)
			if !ok {
				return {}, .Protocol_Error
			}
			more := (status & SERVER_MORE_RESULTS_EXISTS) != 0 &&
				(c.cfg.multi_results || c.cfg.multi_statements)
			if more {
				c.sequence_id = next_in
				c.state = .Wait_Result
			} else {
				c.sequence_id = 0
				c.state = .Ready
			}
			return Event{kind = .Result_Set_End, status_flags = status, warnings = warnings}, .None
		}
		if payload[0] == 0xff {
			ep, ok := parse_err_packet(payload)
			if !ok { return {}, .Protocol_Error }
			c.sequence_id = 0
			c.state = .Ready
			return Event{kind = .ERR, err_packet = ep}, .Server_Error
		}
		vals := core_values_for(c, c.result_col_count)
		cols := core_columns_for(c, c.result_col_count)
		if c.result_mode == .Binary {
			n, derr := decode_binary_row(payload, cols, vals)
			if derr != .None {
				return {}, derr
			}
			c.sequence_id = next_in
			return Event{kind = .Binary_Row, row = payload, values = vals[:n]}, .None
		}
		n, derr := decode_text_row(payload, cols, vals)
		if derr != .None {
			return {}, derr
		}
		c.sequence_id = next_in
		return Event{kind = .Text_Row, row = payload, values = vals[:n]}, .None
	case:
		return {}, .Invalid_State
	}
}

@(private)
handle_prepare :: proc(c: ^Core, payload: []u8) -> (ev: Event, err: Error) {
	if len(payload) == 0 {
		return {}, .Protocol_Error
	}
	next_in := c.sequence_id + 1
	#partial switch c.state {
	case .Wait_Prepare_Response:
		if payload[0] == 0xff {
			ep, ok := parse_err_packet(payload)
			if !ok { return {}, .Protocol_Error }
			c.sequence_id = 0
			c.state = .Ready
			return Event{kind = .ERR, err_packet = ep}, .Server_Error
		}
		if payload[0] != 0x00 || len(payload) < 12 {
			return {}, .Protocol_Error
		}
		stmt_id, _ := read_u32_le(payload[1:5])
		num_cols, _ := read_u16_le(payload[5:7])
		num_params, _ := read_u16_le(payload[7:9])
		warnings, _ := read_u16_le(payload[10:12])
		c.prepare_ok = Prepare_OK{statement_id = stmt_id, num_columns = num_cols,
			num_params = num_params, warnings = warnings}
		c.prepare_params = int(num_params)
		c.prepare_cols = int(num_cols)
		c.result_col_count = int(num_cols)
		c.col_index = 0
		if c.prepare_cols > 32 {
			resize(&c.columns_spill, c.prepare_cols)
		}
		c.sequence_id = next_in
		if num_params > 0 {
			c.prepare_left = int(num_params)
			c.state = .Wait_Prepare_Params
		} else if num_cols > 0 {
			c.state = .Wait_Prepare_Cols
		} else {
			c.sequence_id = 0
			c.state = .Ready
		}
		return Event{kind = .Prepare_OK, prepare_ok = c.prepare_ok}, .None
	case .Wait_Prepare_Params:
		if payload[0] == 0xff {
			ep, ok := parse_err_packet(payload)
			if !ok { return {}, .Protocol_Error }
			c.sequence_id = 0
			c.state = .Ready
			return Event{kind = .ERR, err_packet = ep}, .Server_Error
		}
		if _, ok := parse_column_def(payload); !ok {
			return {}, .Protocol_Error
		}
		c.prepare_left -= 1
		if c.prepare_left <= 0 {
			c.state = .Wait_Prepare_Params_EOF
		}
		c.sequence_id = next_in
		return Event{kind = .None}, .None
	case .Wait_Prepare_Params_EOF:
		if payload[0] == 0xff {
			ep, ok := parse_err_packet(payload)
			if !ok { return {}, .Protocol_Error }
			c.sequence_id = 0
			c.state = .Ready
			return Event{kind = .ERR, err_packet = ep}, .Server_Error
		}
		warnings, status: u16
		valid: bool
		if is_eof_packet(payload) {
			warnings, status, valid = parse_eof_packet(payload)
		} else if payload[0] == 0x00 {
			ok_pkt, ok := parse_ok_packet(payload)
			warnings = ok_pkt.warnings
			status = ok_pkt.status_flags
			valid = ok
		}
		if !valid {
			return {}, .Protocol_Error
		}
		if c.prepare_cols > 0 {
			c.col_index = 0
			c.state = .Wait_Prepare_Cols
		} else {
			c.sequence_id = 0
			c.state = .Ready
		}
		c.sequence_id = next_in if c.state == .Wait_Prepare_Cols else c.sequence_id
		return Event{kind = .EOF, warnings = warnings, status_flags = status}, .None
	case .Wait_Prepare_Cols:
		if payload[0] == 0xff {
			ep, ok := parse_err_packet(payload)
			if !ok { return {}, .Protocol_Error }
			c.sequence_id = 0
			c.state = .Ready
			return Event{kind = .ERR, err_packet = ep}, .Server_Error
		}
		col, ok := parse_column_def(payload)
		if !ok || c.col_index >= c.result_col_count {
			return {}, .Protocol_Error
		}
		cols := core_columns_for(c, c.result_col_count)
		stored := col
		stored.catalog = ""
		stored.schema = ""
		stored.table = ""
		stored.org_table = ""
		stored.name = ""
		stored.org_name = ""
		cols[c.col_index] = stored
		c.col_index += 1
		if c.col_index >= c.result_col_count {
			c.state = .Wait_Prepare_Cols_EOF
		}
		c.sequence_id = next_in
		return Event{kind = .Column_Def, column = col}, .None
	case .Wait_Prepare_Cols_EOF:
		if payload[0] == 0xff {
			ep, ok := parse_err_packet(payload)
			if !ok { return {}, .Protocol_Error }
			c.sequence_id = 0
			c.state = .Ready
			return Event{kind = .ERR, err_packet = ep}, .Server_Error
		}
		warnings, status: u16
		valid: bool
		if is_eof_packet(payload) {
			warnings, status, valid = parse_eof_packet(payload)
		} else if payload[0] == 0x00 {
			ok_pkt, ok := parse_ok_packet(payload)
			warnings = ok_pkt.warnings
			status = ok_pkt.status_flags
			valid = ok
		}
		if !valid {
			return {}, .Protocol_Error
		}
		c.sequence_id = 0
		c.state = .Ready
		return Event{kind = .Result_Set_End, warnings = warnings, status_flags = status}, .None
	case:
		return {}, .Invalid_State
	}
}

@(private)
handle_command_ok :: proc(c: ^Core, payload: []u8) -> (ev: Event, err: Error) {
	if len(payload) == 0 {
		return {}, .Protocol_Error
	}
	if payload[0] == 0x00 {
		ok_pkt, ok := parse_ok_packet(payload)
		if !ok { return {}, .Protocol_Error }
		c.sequence_id = 0
		c.state = .Ready
		return Event{kind = .OK, ok = ok_pkt, status_flags = ok_pkt.status_flags, warnings = ok_pkt.warnings}, .None
	}
	if payload[0] == 0xff {
		ep, ok := parse_err_packet(payload)
		if !ok { return {}, .Protocol_Error }
		c.sequence_id = 0
		c.state = .Ready
		return Event{kind = .ERR, err_packet = ep}, .Server_Error
	}
	return {}, .Protocol_Error
}

