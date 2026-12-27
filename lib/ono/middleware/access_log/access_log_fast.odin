package access_log

// Fast path for a whole log line that fits. Text and JSON are separate straight-line builders so
// every key is one constant literal instead of a runtime slice chosen on every field.

@(private)
log_fast_key_text :: #force_inline proc(out: ^Log_Out, first: ^bool, key: string) {
	if !first^ {
		log_out_put_byte(out, ' ')
	}
	first^ = false
	log_out_put_string(out, key)
}

@(private)
log_fast_key_json :: #force_inline proc(out: ^Log_Out, first: ^bool, key: string) {
	if !first^ {
		log_out_put_byte(out, ',')
	}
	first^ = false
	log_out_put_string(out, key)
}

@(private)
log_write_text_value :: proc(out: ^Log_Out, s: string) {
	// Copy safe text directly; an unsafe byte rolls back and rewrites the value quoted.
	start := out.len
	if out.overflow {
		return
	}
	i := 0
	for i < len(s) {
		j := i
		for j < len(s) {
			c := s[j]
			if c >= 0x20 && c < 0x7f && c != '"' && c != '\\' && c != '=' {
				j += 1
				continue
			}
			if c >= 0x80 {
				ul := log_utf8_len(s, j)
				if ul > 0 {
					j += ul
					continue
				}
			}
			break
		}
		if j > i {
			log_out_put_bytes(out, transmute([]u8)s[i:j])
			if out.overflow {
				return
			}
			i = j
		}
		if i >= len(s) {
			return
		}
		out.len = start
		log_out_put_byte(out, '"')
		log_write_escaped(out, s)
		log_out_put_byte(out, '"')
		return
	}
}

@(private)
log_write_line_fast_text :: proc(out: ^Log_Out, b: ^Log_Buffer, r: ^Log_Record) -> bool {
	first := true
	if .Time in b.fields {
		log_fast_key_text(out, &first, "time=")
		log_write_time_value(out, b, r.time_unix_ns)
	}
	if .Method in b.fields {
		log_fast_key_text(out, &first, "method=")
		log_write_text_value(out, r.method)
	}
	if .Path in b.fields {
		log_fast_key_text(out, &first, "path=")
		log_write_text_value(out, r.path)
	}
	if .Query in b.fields {
		log_fast_key_text(out, &first, "query=")
		log_write_text_value(out, r.query)
	}
	if .Status in b.fields {
		log_fast_key_text(out, &first, "status=")
		log_out_put_u64(out, u64(r.status))
	}
	if .Bytes in b.fields {
		log_fast_key_text(out, &first, "bytes=")
		log_out_put_i64(out, r.body_bytes)
	}
	if .Duration in b.fields {
		log_fast_key_text(out, &first, "duration=")
		log_out_put_i64(out, r.duration_ns)
	}
	if .Address in b.fields {
		log_fast_key_text(out, &first, "address=")
		log_write_text_value(out, r.address)
	}
	if .User_Agent in b.fields {
		log_fast_key_text(out, &first, "user_agent=")
		log_write_text_value(out, r.user_agent)
	}
	if .Referer in b.fields {
		log_fast_key_text(out, &first, "referer=")
		log_write_text_value(out, r.referer)
	}
	if .Request_Id in b.fields {
		log_fast_key_text(out, &first, "request_id=")
		log_write_text_value(out, r.request_id)
	}
	if .Route in b.fields {
		log_fast_key_text(out, &first, "route=")
		log_write_text_value(out, r.route)
	}
	return !out.overflow
}

@(private)
log_write_line_fast_json :: proc(out: ^Log_Out, b: ^Log_Buffer, r: ^Log_Record) -> bool {
	first := true
	if .Time in b.fields {
		log_fast_key_json(out, &first, "\"time\":\"")
		log_write_time_value(out, b, r.time_unix_ns)
		log_out_put_byte(out, '"')
	}
	if .Method in b.fields {
		log_fast_key_json(out, &first, "\"method\":\"")
		log_write_escaped(out, r.method)
		log_out_put_byte(out, '"')
	}
	if .Path in b.fields {
		log_fast_key_json(out, &first, "\"path\":\"")
		log_write_escaped(out, r.path)
		log_out_put_byte(out, '"')
	}
	if .Query in b.fields {
		log_fast_key_json(out, &first, "\"query\":\"")
		log_write_escaped(out, r.query)
		log_out_put_byte(out, '"')
	}
	if .Status in b.fields {
		log_fast_key_json(out, &first, "\"status\":")
		log_out_put_u64(out, u64(r.status))
	}
	if .Bytes in b.fields {
		log_fast_key_json(out, &first, "\"bytes\":")
		log_out_put_i64(out, r.body_bytes)
	}
	if .Duration in b.fields {
		log_fast_key_json(out, &first, "\"duration\":")
		log_out_put_i64(out, r.duration_ns)
	}
	if .Address in b.fields {
		log_fast_key_json(out, &first, "\"address\":\"")
		log_write_escaped(out, r.address)
		log_out_put_byte(out, '"')
	}
	if .User_Agent in b.fields {
		log_fast_key_json(out, &first, "\"user_agent\":\"")
		log_write_escaped(out, r.user_agent)
		log_out_put_byte(out, '"')
	}
	if .Referer in b.fields {
		log_fast_key_json(out, &first, "\"referer\":\"")
		log_write_escaped(out, r.referer)
		log_out_put_byte(out, '"')
	}
	if .Request_Id in b.fields {
		log_fast_key_json(out, &first, "\"request_id\":\"")
		log_write_escaped(out, r.request_id)
		log_out_put_byte(out, '"')
	}
	if .Route in b.fields {
		log_fast_key_json(out, &first, "\"route\":\"")
		log_write_escaped(out, r.route)
		log_out_put_byte(out, '"')
	}
	if out.overflow {
		return false
	}
	log_out_put_byte(out, '}')
	return !out.overflow
}
