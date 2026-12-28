package realtime

import njson "onaz:encoding/njson"

// parse_envelope reads id, event and the raw data span of one message in one cursor pass.
@(private)
parse_envelope :: proc(table: []Hash_Entry, max_name_len: int, src: []u8, key_scratch: ^[dynamic]u8, value_scratch: ^[dynamic]u8) -> Envelope {
	env := Envelope{event_index = -1}
	c := njson.cursor_init(src)
	kind, kerr := njson.cursor_peek_kind(&c)
	if kerr.code != .None {
		env.problem = .Bad_Json
		return env
	}
	if kind != .Object {
		if _, rerr := njson.cursor_read_raw(&c); rerr.code != .None {
			env.problem = .Bad_Json
			return env
		}
		if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
			env.problem = .Bad_Json
			return env
		}
		env.problem = .Bad_Envelope
		return env
	}
	if eerr := njson.cursor_enter_object(&c); eerr.code != .None {
		env.problem = .Bad_Json
		return env
	}
	seen_id := false
	seen_event := false
	seen_data := false
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, key_scratch)
		if ferr.code != .None {
			env.problem = .Bad_Json
			break
		}
		if !has_more {
			break
		}
		switch key {
		case "id":
			if seen_id {
				env.problem = .Bad_Envelope
			} else {
				seen_id = true
				env.id_present = true
				env.problem = parse_id_field(&c, &env, value_scratch)
			}
		case "event":
			if seen_event {
				env.problem = .Bad_Envelope
			} else {
				seen_event = true
				env.problem = parse_event_field(table, max_name_len, &c, &env, value_scratch)
			}
		case "data":
			if seen_data {
				env.problem = .Bad_Envelope
			} else {
				seen_data = true
				raw, rerr := njson.cursor_read_raw(&c)
				if rerr.code != .None {
					env.problem = .Bad_Json
				} else {
					env.data_raw = raw
					env.data_present = true
				}
			}
		case:
			if serr := njson.cursor_skip(&c); serr.code != .None {
				env.problem = .Bad_Json
			}
		}
		if env.problem != .None {
			break
		}
	}
	if env.problem == .None {
		if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
			env.problem = .Bad_Json
		}
	}
	return env
}

// parse_id_field reads and validates the id value at the cursor into env.
@(private)
parse_id_field :: proc(c: ^njson.Cursor, env: ^Envelope, value_scratch: ^[dynamic]u8) -> Problem_Kind {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None {
		return .Bad_Json
	}
	switch kind {
	case .String:
		s, _, serr := njson.cursor_read_string(c, value_scratch)
		if serr.code != .None {
			return .Bad_Json
		}
		if len(s) > MAX_ID_TEXT_BYTES {
			return .None
		}
		id: Id
		id.kind = .String
		id.text_len = u8(len(s))
		copy(id.text[:], transmute([]u8)s)
		env.id = id
		env.id_valid = true
		return .None
	case .Float:
		pn, perr := njson.cursor_read_number(c)
		if perr.code != .None {
			return .Bad_Json
		}
		// pn is the private number result of njson; its fields are read here, where the type is inferred.
		switch pn.kind {
		case .Int:
			if pn.i_val >= -ID_NUMBER_MAX && pn.i_val <= ID_NUMBER_MAX {
				env.id = Id{kind = .Number, num = pn.i_val}
				env.id_valid = true
			}
		case .Uint:
			if pn.u_val <= u64(ID_NUMBER_MAX) {
				env.id = Id{kind = .Number, num = i64(pn.u_val)}
				env.id_valid = true
			}
		case .Float:
			f := pn.f_val
			limit := f64(ID_NUMBER_MAX)
			if f >= -limit && f <= limit {
				iv := i64(f)
				if f64(iv) == f {
					env.id = Id{kind = .Number, num = iv}
					env.id_valid = true
				}
			}
		case .Null, .Bool, .String, .Array, .Object:
		}
		return .None
	case .Null, .Bool, .Array, .Object, .Int, .Uint:
		if serr := njson.cursor_skip(c); serr.code != .None {
			return .Bad_Json
		}
		return .None
	}
	return .None
}

// parse_event_field reads the event name at the cursor and looks it up in the route table.
@(private)
parse_event_field :: proc(table: []Hash_Entry, max_name_len: int, c: ^njson.Cursor, env: ^Envelope, value_scratch: ^[dynamic]u8) -> Problem_Kind {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None {
		return .Bad_Json
	}
	if kind != .String {
		if serr := njson.cursor_skip(c); serr.code != .None {
			return .Bad_Json
		}
		return .None
	}
	s, _, serr := njson.cursor_read_string(c, value_scratch)
	if serr.code != .None {
		return .Bad_Json
	}
	if len(s) == 0 {
		return .None
	}
	env.event_ok = true
	if idx, ok := hash_find(table, max_name_len, s); ok {
		env.event_index = idx
	}
	return .None
}
