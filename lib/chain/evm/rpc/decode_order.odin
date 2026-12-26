package evm_rpc

import "base:intrinsics"
import njson "onaz:encoding/njson"

@(private)
LOG_ORDER_MAX :: 16

@(private)
LOG_REQUIRED_MASK :: u64((1 << 0) | (1 << 1) | (1 << 2))

// decode_log_skip_unknown skips an unknown value, fast for plain ASCII strings.
@(private, require_results)
decode_log_skip_unknown :: #force_inline proc(p: ^Decode_Parser) -> Decode_Error {
	c := &p.cursor
	src := c.src
	pos := c.pos
	if pos < len(src) && src[pos] == '"' {
		close := decode_raw_scan_key_quote(src, pos + 1)
		if close >= 0 {
			c.pos = close + 1
			return nil
		}
	}
	if serr := njson.cursor_skip(c); serr.code != .None {
		return decode_syntax_error(serr)
	}
	return nil
}

// Log_Order_Entry remembers one key span and its spec index (-1 unknown).
@(private)
Log_Order_Entry :: struct {
	off:   u32,
	len:   u16,
	index: i16,
}

// Log_Order_State is the previous log's key order and the current capture.
@(private)
Log_Order_State :: struct {
	entries:  [LOG_ORDER_MAX]Log_Order_Entry,
	learned:  u8,
	written:  u8,
	active:   bool,
	overflow: bool,
}

// decode_log_bytes_eq compares two equal-length key spans inside src.
@(private, require_results)
decode_log_bytes_eq :: #force_inline proc(src: []u8, a, b, n: int) -> bool #no_bounds_check {
	if a == b { return true }
	sa := uintptr(raw_data(src)) + uintptr(a)
	sb := uintptr(raw_data(src)) + uintptr(b)
	i := 0
	for ; i + 8 <= n; i += 8 {
		if intrinsics.unaligned_load((^u64)(sa + uintptr(i))) !=
			intrinsics.unaligned_load((^u64)(sb + uintptr(i))) {
			return false
		}
	}
	if i + 4 <= n {
		if intrinsics.unaligned_load((^u32)(sa + uintptr(i))) !=
			intrinsics.unaligned_load((^u32)(sb + uintptr(i))) {
			return false
		}
		i += 4
	}
	for ; i < n; i += 1 {
		if (^u8)(sa + uintptr(i))^ != (^u8)(sb + uintptr(i))^ {
			return false
		}
	}
	return true
}

// decode_log_unknown_key matches a remembered unknown key span at the cursor.
@(private, require_results)
decode_log_unknown_key :: #force_inline proc(
	p: ^Decode_Parser,
	first: bool,
	e: Log_Order_Entry,
) -> bool #no_bounds_check {
	c := &p.cursor
	src := c.src
	n := len(src)
	pos := c.pos
	if pos >= n || src[pos] == '}' {
		return false
	}
	if !first {
		if src[pos] != ',' {
			return false
		}
		pos += 1
	}
	if pos >= n || src[pos] != '"' {
		return false
	}
	plen := int(e.len)
	poff := int(e.off)
	kstart := pos + 1
	// kstart+plen+2 < n and poff+plen <= n keep every read below inside src.
	if poff < 0 || poff > n - plen || kstart >= n - plen - 2 {
		return false
	}
	if src[kstart + plen] != '"' || src[kstart + plen + 1] != ':' ||
		src[kstart + plen + 2] <= ' ' {
		return false
	}
	if !decode_log_bytes_eq(src, kstart, poff, plen) {
		return false
	}
	c.pos = kstart + plen + 2
	return true
}

// decode_log_order_record stores the current key: index for known, span for unknown.
@(private)
decode_log_order_record :: #force_inline proc(
	o: ^Log_Order_State,
	key_pos, cur_pos: int,
	first: bool,
	index: int,
) {
	if o.overflow {
		return
	}
	if int(o.written) >= LOG_ORDER_MAX {
		o.overflow = true
		return
	}
	if index >= 0 {
		o.entries[int(o.written)].index = i16(index)
		o.written += 1
		return
	}
	koff := key_pos + (0 if first else 1) + 1
	klen := cur_pos - koff - 2
	if klen < 0 || klen > 65535 || koff < 0 || uintptr(koff) > uintptr(max(u32)) {
		o.overflow = true
		return
	}
	o.entries[int(o.written)] = Log_Order_Entry{
		off   = u32(koff),
		len   = u16(klen),
		index = -1,
	}
	o.written += 1
}

// decode_log_order_commit keeps a complete capture as the next expected order.
@(private)
decode_log_order_commit :: #force_inline proc(o: ^Log_Order_State) {
	if !o.overflow {
		o.learned = o.written
	} else {
		o.learned = 0
	}
	o.written = 0
	o.overflow = false
	o.active = o.learned > 0
}

// decode_log_field_at_index decodes one LOG_FIELDS entry into its Log member.
@(private, require_results)
decode_log_field_at_index :: #force_inline proc(p: ^Decode_Parser, out: ^Log, index: int) -> Decode_Error {
	switch index {
	case 0:
		return decode_read_address_into(p, &out.address)
	case 1:
		topics, handled, terr := decode_topics_fast(p)
		if !handled {
			topics, terr = decode_topics_value(p)
		}
		if terr != .None {
			return terr
		}
		out.topics = topics
		return .None
	case 2:
		if p.cursor.pos < len(p.cursor.src) && p.cursor.src[p.cursor.pos] == '"' {
			if data, yes, derr := decode_raw_bytes(p); yes {
				if derr != .None {
					return derr
				}
				out.data = data
				return .None
			}
		}
		data, err := decode_read_bytes(p)
		if err != .None {
			return err
		}
		out.data = data
		return .None
	case 3:
		return decode_fast_opt_u64(p, &out.block_number)
	case 4:
		return decode_fast_opt_hash(p, &out.block_hash)
	case 5:
		return decode_fast_opt_hash(p, &out.transaction_hash)
	case 6:
		return decode_fast_opt_u64(p, &out.transaction_index)
	case 7:
		return decode_fast_opt_u64(p, &out.log_index)
	case 8:
		value, err := decode_read_bool(p)
		if err != .None {
			return err
		}
		out.removed = value
		return .None
	}
	return Decode_Error.Invalid_Json
}

// decode_log_replay_key matches one constant key, then decodes its field.
@(private, require_results)
decode_log_replay_key :: #force_inline proc(
	p: ^Decode_Parser,
	out: ^Log,
	$INDEX: int,
	$KEY: string,
	seen: u64,
	first: bool,
) -> (ok: bool, seen_out: u64, err: Decode_Error) {
	if !decode_fast_key(p, first, KEY) { return false, seen, nil }
	if seen & (1 << uint(INDEX)) != 0 { return true, seen, .Invalid_Json }
	return true, seen | (1 << uint(INDEX)), decode_log_field_at_index(p, out, INDEX)
}

// decode_log_replay_known selects the constant key of a remembered LOG_FIELDS index.
@(private, require_results)
decode_log_replay_known :: #force_inline proc(
	p: ^Decode_Parser,
	out: ^Log,
	index: int,
	seen: u64,
	first: bool,
) -> (ok: bool, seen_out: u64, err: Decode_Error) {
	switch index {
	case 0: return decode_log_replay_key(p, out, 0, "address", seen, first)
	case 1: return decode_log_replay_key(p, out, 1, "topics", seen, first)
	case 2: return decode_log_replay_key(p, out, 2, "data", seen, first)
	case 3: return decode_log_replay_key(p, out, 3, "blockNumber", seen, first)
	case 4: return decode_log_replay_key(p, out, 4, "blockHash", seen, first)
	case 5: return decode_log_replay_key(p, out, 5, "transactionHash", seen, first)
	case 6: return decode_log_replay_key(p, out, 6, "transactionIndex", seen, first)
	case 7: return decode_log_replay_key(p, out, 7, "logIndex", seen, first)
	case 8: return decode_log_replay_key(p, out, 8, "removed", seen, first)
	}
	return false, seen, .Invalid_Json
}

// decode_log_replay_learned runs the remembered key sequence and closes a
// fully matching compact object. closed=false leaves the cursor for the loop.
@(private, require_results)
decode_log_replay_learned :: proc(
	p: ^Decode_Parser,
	out: ^Log,
	seen: u64,
	first: bool,
) -> (seen_out: u64, first_out: bool, closed: bool, err: Decode_Error) {
	o := &p.log_order
	specs := LOG_FIELDS[:]
	s := seen
	f := first
	written := int(o.written)
	limit := int(o.learned)
	matched := true
	for written < limit {
		e := o.entries[written]
		if e.index >= 0 && int(e.index) < len(specs) {
			ok: bool
			rerr: Decode_Error
			ok, s, rerr = decode_log_replay_known(p, out, int(e.index), s, f)
			if !ok {
				matched = false
				break
			}
			if rerr != .None {
				return s, f, false, rerr
			}
		} else {
			if !decode_log_unknown_key(p, f, e) {
				matched = false
				break
			}
			if serr := decode_log_skip_unknown(p); serr != .None {
				return s, f, false, serr
			}
		}
		written += 1
		f = false
	}
	o.written = u8(written)
	if !matched {
		o.active = false
	}
	pos := p.cursor.pos
	if matched && written == limit && pos < len(p.cursor.src) && p.cursor.src[pos] == '}' {
		p.cursor.pos = pos + 1
		if p.cursor.depth > 0 {
			p.cursor.depth -= 1
		}
		return s, f, true, nil
	}
	return s, f, false, nil
}

// decode_log_fields enters a log object then uses the learned field loop.
@(private, require_results)
decode_log_fields :: proc(p: ^Decode_Parser, out: ^Log) -> Decode_Error {
	if err := njson.cursor_enter_object(&p.cursor); err.code != .None {
		return Decode_Error.Wrong_Type if err.code == .Syntax else decode_syntax_error(err)
	}
	return decode_log_fields_at(p, out, 0, true, 0)
}

// decode_log_fields_at continues the shared log field loop with order learning.
@(private, require_results)
decode_log_fields_at :: proc(
	p: ^Decode_Parser,
	out: ^Log,
	seen_in: u64,
	first_in: bool,
	hint_in: int,
) -> Decode_Error {
	specs := LOG_FIELDS[:]
	o := &p.log_order
	seen := seen_in
	first := first_in
	hint := hint_in
	if o.active && o.written < o.learned {
		closed := false
		rerr: Decode_Error
		seen, first, closed, rerr = decode_log_replay_learned(p, out, seen, first)
		if rerr != .None {
			return rerr
		}
		if closed {
			if seen & LOG_REQUIRED_MASK != LOG_REQUIRED_MASK {
				return Decode_Error.Missing_Field
			}
			decode_log_order_commit(o)
			return nil
		}
	}
	for {
		index := -1
		has_more := false
		raw_ok := false
		key_pos := p.cursor.pos
		if ri, rm, rok := decode_raw_key_step(p, specs, first, hint); rok {
			index, has_more, raw_ok = ri, rm, true
		} else {
			key, more, ferr := njson.cursor_next_field(&p.cursor, &first, &p.scratch)
			if ferr.code != .None {
				return decode_syntax_error(ferr)
			}
			has_more = more
			if has_more {
				o.overflow = true
				if len(key) > 0 {
					firstc := key[0]
					for spec, i in specs {
						if len(spec.key) != len(key) || spec.key[0] != firstc {
							continue
						}
						if spec.key == key {
							index = i
							break
						}
					}
				}
			}
		}
		if !has_more {
			break
		}
		if raw_ok {
			decode_log_order_record(o, key_pos, p.cursor.pos, first, index)
		}
		first = false
		if index < 0 {
			if serr := decode_log_skip_unknown(p); serr != .None {
				return serr
			}
			continue
		}
		hint = index + 1
		if hint >= len(specs) {
			hint = 0
		}
		bit := u64(1) << uint(index)
		if seen & bit != 0 {
			return Decode_Error.Invalid_Json
		}
		seen |= bit
		if err := decode_log_field_at_index(p, out, index); err != .None {
			return err
		}
	}
	if seen & LOG_REQUIRED_MASK != LOG_REQUIRED_MASK {
		return Decode_Error.Missing_Field
	}
	decode_log_order_commit(o)
	return nil
}
