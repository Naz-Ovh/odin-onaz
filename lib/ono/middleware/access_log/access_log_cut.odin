package access_log

// Cut path for a line that is longer than the buffer. Long string values are shortened with the
// LOG_CUT_MARK marker, and fields are dropped only when even the fixed parts cannot fit.

@(private)
Log_Field_Kind :: enum u8 {
	Time,
	Int,
	String,
}

@(private)
Log_Field_Info :: struct {
	field:       Log_Field,
	kind:        Log_Field_Kind,
	str:         string,
	content_len: int,
	quoted:      bool, // Text mode: the value must be quoted.
}

@(private)
log_field_string :: proc(r: ^Log_Record, field: Log_Field) -> string {
	switch field {
	case .Method:
		return r.method
	case .Path:
		return r.path
	case .Query:
		return r.query
	case .Address:
		return r.address
	case .User_Agent:
		return r.user_agent
	case .Referer:
		return r.referer
	case .Request_Id:
		return r.request_id
	case .Route:
		return r.route
	case .Time, .Status, .Bytes, .Duration:
		return ""
	}
	return ""
}

@(private)
log_field_int :: proc(r: ^Log_Record, field: Log_Field) -> i64 {
	switch field {
	case .Status:
		return i64(r.status)
	case .Bytes:
		return r.body_bytes
	case .Duration:
		return r.duration_ns
	case .Time, .Method, .Path, .Query, .Address, .User_Agent, .Referer, .Request_Id, .Route:
		return 0
	}
	return 0
}

@(private)
log_i64_len :: proc(value: i64) -> int {
	if value >= 0 {
		return log_u64_len(u64(value))
	}
	return 1 + log_u64_len(u64(-(value + 1)) + 1)
}

@(private)
log_u64_len :: proc(value: u64) -> int {
	n := 1
	v := value
	for v >= 10 {
		v /= 10
		n += 1
	}
	return n
}

@(private)
log_collect_fields :: proc(b: ^Log_Buffer, r: ^Log_Record, infos: ^[LOG_FIELD_COUNT]Log_Field_Info, json: bool) -> int {
	n := 0
	for field in Log_Field {
		if !(field in b.fields) {
			continue
		}
		info := Log_Field_Info{field = field}
		switch field {
		case .Time:
			info.kind = .Time
			info.content_len = LOG_TIME_LEN
		case .Status, .Bytes, .Duration:
			info.kind = .Int
			info.content_len = log_i64_len(log_field_int(r, field))
		case .Method, .Path, .Query, .Address, .User_Agent, .Referer, .Request_Id, .Route:
			info.kind = .String
			info.str = log_field_string(r, field)
			if json {
				info.content_len = log_escaped_len(info.str)
				info.quoted = true
			} else {
				quoted, elen := log_text_scan(info.str)
				info.quoted = quoted
				info.content_len = elen
			}
		}
		infos[n] = info
		n += 1
	}
	return n
}

@(private)
log_fixed_cost :: proc(infos: []Log_Field_Info, json: bool) -> int {
	cost := 2 if json else 0
	n := len(infos)
	if n > 1 {
		cost += n - 1
	}
	for info in infos {
		key_len := len(LOG_FIELD_KEYS[int(info.field)])
		cost += key_len + (3 if json else 1)
		switch info.kind {
		case .Time:
			cost += (2 if json else 0) + LOG_TIME_LEN
		case .Int:
			cost += info.content_len
		case .String:
			if json || info.quoted {
				cost += 2
			}
		}
	}
	return cost
}

@(private)
log_assign_budgets :: proc(infos: ^[LOG_FIELD_COUNT]Log_Field_Info, n, extra: int, budgets: ^[LOG_FIELD_COUNT]int) -> bool {
	budgets^ = {}
	var_idx: [LOG_FIELD_COUNT]int
	vcount := 0
	for i in 0 ..< n {
		if infos[i].kind == .String {
			var_idx[vcount] = i
			vcount += 1
		}
	}
	if vcount == 0 {
		return extra >= 0
	}
	budget := extra
	for _ in 0 ..< LOG_FIELD_COUNT + 2 {
		done: [LOG_FIELD_COUNT]bool
		budgets^ = {}
		active := vcount
		rem := budget
		for active > 0 {
			share := rem / active
			progressed := false
			for vi in 0 ..< vcount {
				idx := var_idx[vi]
				if done[idx] {
					continue
				}
				clen := infos[idx].content_len
				if clen <= share {
					budgets[idx] = clen
					rem -= clen
					done[idx] = true
					active -= 1
					progressed = true
				}
			}
			if progressed {
				continue
			}
			for vi in 0 ..< vcount {
				idx := var_idx[vi]
				if !done[idx] {
					budgets[idx] = share
					done[idx] = true
				}
			}
			break
		}
		cut_count := 0
		mark_ok := true
		for vi in 0 ..< vcount {
			idx := var_idx[vi]
			if budgets[idx] < infos[idx].content_len {
				cut_count += 1
				if budgets[idx] < len(LOG_CUT_MARK) {
					mark_ok = false
				}
			}
		}
		if cut_count == 0 {
			return true
		}
		if !mark_ok {
			return false
		}
		need := extra - cut_count * len(LOG_CUT_MARK)
		if need < 0 {
			return false
		}
		if need >= budget {
			return true
		}
		budget = need
	}
	return false
}

@(private)
log_write_line_cut :: proc(b: ^Log_Buffer, r: ^Log_Record, start: int) {
	json := b.format == .Json
	infos: [LOG_FIELD_COUNT]Log_Field_Info
	n := log_collect_fields(b, r, &infos, json)
	capacity := len(b.buf) - 1
	budgets: [LOG_FIELD_COUNT]int
	for n > 0 {
		fixed := log_fixed_cost(infos[:n], json)
		if fixed <= capacity && log_assign_budgets(&infos, n, capacity - fixed, &budgets) {
			break
		}
		n -= 1
	}
	out := Log_Out{buf = b.buf[start:], limit = capacity}
	if n == 0 {
		if json {
			log_out_put_byte(&out, '{')
			log_out_put_byte(&out, '}')
		}
	} else {
		if json {
			log_out_put_byte(&out, '{')
		}
		for i in 0 ..< n {
			if i > 0 {
				log_out_put_byte(&out, ',' if json else ' ')
			}
			info := &infos[i]
			key := LOG_FIELD_KEYS[int(info.field)]
			if json {
				log_out_put_byte(&out, '"')
				log_out_put_string(&out, key)
				log_out_put_string(&out, "\":")
			} else {
				log_out_put_string(&out, key)
				log_out_put_byte(&out, '=')
			}
			switch info.kind {
			case .Time:
				if json {
					log_out_put_byte(&out, '"')
				}
				log_write_time_value(&out, b, r.time_unix_ns)
				if json {
					log_out_put_byte(&out, '"')
				}
			case .Int:
				log_out_put_i64(&out, log_field_int(r, info.field))
			case .String:
				cut := info.content_len > budgets[i]
				content_limit := budgets[i]
				if cut {
					content_limit -= len(LOG_CUT_MARK)
				}
				if json {
					log_out_put_byte(&out, '"')
					log_write_escaped_capped(&out, info.str, content_limit)
					if cut {
						log_out_put_string(&out, LOG_CUT_MARK)
					}
					log_out_put_byte(&out, '"')
				} else if info.quoted {
					log_out_put_byte(&out, '"')
					log_write_escaped_capped(&out, info.str, content_limit)
					if cut {
						log_out_put_string(&out, LOG_CUT_MARK)
					}
					log_out_put_byte(&out, '"')
				} else {
					log_write_bare_capped(&out, info.str, content_limit)
					if cut {
						log_out_put_string(&out, LOG_CUT_MARK)
					}
				}
			}
		}
		if json {
			log_out_put_byte(&out, '}')
		}
	}
	if out.overflow {
		// The budget should always fit. If a malformed condition still overflows, keep a valid line.
		out = Log_Out{buf = b.buf[start:], limit = capacity}
		if json {
			log_out_put_byte(&out, '{')
			log_out_put_byte(&out, '}')
		}
	}
	b.len = start + out.len
	b.buf[b.len] = '\n'
	b.len += 1
}
