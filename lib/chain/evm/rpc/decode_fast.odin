package evm_rpc

import "base:intrinsics"
import njson "onaz:encoding/njson"
import types "onaz:chain/evm/types"

// decode_fast_key consumes a compact expected field key plus colon.
// #no_bounds_check proof: pos+klen+3 < n is checked before each src byte,
// and key byte loads stay inside key because klen covers every offset.
@(private, require_results)
decode_fast_key :: #force_inline proc(p: ^Decode_Parser, first: bool, key: string) -> bool #no_bounds_check {
	c := &p.cursor
	src := c.src
	pos := c.pos
	n := len(src)
	klen := len(key)
	if pos >= n {
		return false
	}
	if !first {
		if src[pos] != ',' {
			return false
		}
		pos += 1
	}
	if pos + klen + 3 >= n {
		return false
	}
	if src[pos] != '"' || src[pos + klen + 1] != '"' ||
		src[pos + klen + 2] != ':' || src[pos + klen + 3] <= ' ' {
		return false
	}
	sbase := uintptr(raw_data(src)) + uintptr(pos + 1)
	kbase := uintptr(raw_data(transmute([]u8)key))
	if klen >= 8 {
		i := 0
		for ; i + 8 <= klen; i += 8 {
			if intrinsics.unaligned_load((^u64)(sbase + uintptr(i))) !=
				intrinsics.unaligned_load((^u64)(kbase + uintptr(i))) {
				return false
			}
		}
		if i < klen {
			off := uintptr(klen - 8)
			if intrinsics.unaligned_load((^u64)(sbase + off)) !=
				intrinsics.unaligned_load((^u64)(kbase + off)) {
				return false
			}
		}
	} else if klen >= 4 {
		if intrinsics.unaligned_load((^u32)(sbase)) !=
			intrinsics.unaligned_load((^u32)(kbase)) {
			return false
		}
		off := uintptr(klen - 4)
		if intrinsics.unaligned_load((^u32)(sbase + off)) !=
			intrinsics.unaligned_load((^u32)(kbase + off)) {
			return false
		}
	} else {
		for i in 0 ..< klen {
			if src[pos + 1 + i] != key[i] {
				return false
			}
		}
	}
	c.pos = pos + klen + 3
	return true
}

@(private, require_results)
decode_fast_opt_u64 :: #force_inline proc(p: ^Decode_Parser, out: ^Maybe(u64)) -> Decode_Error {
	c := &p.cursor
	if c.pos < len(c.src) {
		ch := c.src[c.pos]
		if ch == 'n' {
			if err := decode_take_null(p); err != .None {
				return err
			}
			out^ = nil
			return .None
		}
		if ch == '"' {
			v: u64
			if decode_raw_u64(p, &v) {
				out^ = v
				return .None
			}
		} else if ch <= ' ' {
			kind, kerr := decode_peek(p)
			if kerr != .None {
				return kerr
			}
			if kind == .Null {
				if err := decode_take_null(p); err != .None {
					return err
				}
				out^ = nil
				return .None
			}
			v, err := decode_read_u64_kind(p, kind)
			if err != .None {
				return err
			}
			out^ = v
			return .None
		}
	}
	v, err := decode_read_u64(p)
	if err == .None {
		out^ = v
	}
	return err
}

@(private, require_results)
decode_fast_opt_hash :: #force_inline proc(p: ^Decode_Parser, out: ^Maybe(types.Hash)) -> Decode_Error {
	c := &p.cursor
	if c.pos < len(c.src) {
		ch := c.src[c.pos]
		if ch == 'n' {
			if err := decode_take_null(p); err != .None {
				return err
			}
			out^ = nil
			return .None
		}
		if ch == '"' {
			h: types.Hash
			if decode_raw_hash(p, &h) {
				out^ = h
				return .None
			}
		} else if ch <= ' ' {
			kind, kerr := decode_peek(p)
			if kerr != .None {
				return kerr
			}
			if kind == .Null {
				if err := decode_take_null(p); err != .None {
					return err
				}
				out^ = nil
				return .None
			}
			value, err := decode_read_hash_kind(p, kind)
			if err != .None {
				return err
			}
			out^ = value
			return .None
		}
	}
	value, err := decode_read_hash(p)
	if err == .None {
		out^ = value
	}
	return err
}

// decode_log_fast_seen records one fast-path field as seen and advances the hint.
@(private)
decode_log_fast_seen :: #force_inline proc(seen: ^u64, hint: ^int, index: int) {
	seen^ |= u64(1) << uint(index)
	hint^ = index + 1
	if hint^ >= len(LOG_FIELDS) {
		hint^ = 0
	}
}

// decode_log_fast_options decodes the ordered optional fields after data.
// matched=false means a key fell outside the common order; err reports a value error.
@(private, require_results)
decode_log_fast_options :: #force_inline proc(
	p: ^Decode_Parser,
	out: ^Log,
	seen: ^u64,
	hint: ^int,
) -> (matched: bool, err: Decode_Error) {
	if !decode_fast_key(p, false, "blockNumber") {
		return false, .None
	}
	if uerr := decode_fast_opt_u64(p, &out.block_number); uerr != .None {
		return true, uerr
	}
	decode_log_fast_seen(seen, hint, 3)
	if !decode_fast_key(p, false, "blockHash") {
		return false, .None
	}
	if herr := decode_fast_opt_hash(p, &out.block_hash); herr != .None {
		return true, herr
	}
	decode_log_fast_seen(seen, hint, 4)
	if !decode_fast_key(p, false, "transactionHash") {
		return false, .None
	}
	if herr := decode_fast_opt_hash(p, &out.transaction_hash); herr != .None {
		return true, herr
	}
	decode_log_fast_seen(seen, hint, 5)
	if !decode_fast_key(p, false, "transactionIndex") {
		return false, .None
	}
	if uerr := decode_fast_opt_u64(p, &out.transaction_index); uerr != .None {
		return true, uerr
	}
	decode_log_fast_seen(seen, hint, 6)
	if !decode_fast_key(p, false, "logIndex") {
		return false, .None
	}
	if uerr := decode_fast_opt_u64(p, &out.log_index); uerr != .None {
		return true, uerr
	}
	decode_log_fast_seen(seen, hint, 7)
	return true, .None
}

// decode_log_fast decodes the common compact key order. When a key or order
// differs it hands the partial Log and cursor to the shared field loop.
@(private, require_results)
decode_log_fast :: proc(p: ^Decode_Parser) -> (out: Log, handled: bool, err: Decode_Error) {
	saved := p.cursor
	if eerr := njson.cursor_enter_object(&p.cursor); eerr.code != .None {
		p.cursor = saved
		return {}, false, .None
	}
	handover :: proc(p: ^Decode_Parser, out: ^Log, seen: u64, first: bool, hint: int) -> (Log, bool, Decode_Error) {
		err := decode_log_fields_at(p, out, seen, first, hint)
		if err != .None {
			log_destroy(out, p.allocator)
			out^ = {}
			return {}, true, err
		}
		return out^, true, .None
	}
	fail :: proc(p: ^Decode_Parser, out: ^Log, err: Decode_Error) -> (Log, bool, Decode_Error) {
		log_destroy(out, p.allocator)
		out^ = {}
		return {}, true, err
	}
	seen: u64
	hint := 0
	first := true
	if !decode_fast_key(p, true, "address") {
		return handover(p, &out, seen, first, hint)
	}
	if aerr := decode_read_address_into(p, &out.address); aerr != .None {
		return fail(p, &out, aerr)
	}
	decode_log_fast_seen(&seen, &hint, 0)
	first = false
	if !decode_fast_key(p, false, "topics") {
		return handover(p, &out, seen, first, hint)
	}
	topics, topics_handled, terr := decode_topics_fast(p)
	if !topics_handled {
		topics, terr = decode_topics_value(p)
	}
	if terr != .None {
		return fail(p, &out, terr)
	}
	out.topics = topics
	decode_log_fast_seen(&seen, &hint, 1)
	if !decode_fast_key(p, false, "data") {
		return handover(p, &out, seen, first, hint)
	}
	if p.cursor.pos < len(p.cursor.src) && p.cursor.src[p.cursor.pos] == '"' {
		if data, yes, derr := decode_raw_bytes(p); yes {
			if derr != .None {
				return fail(p, &out, derr)
			}
			out.data = data
		} else {
			fallback_data, ferr := decode_read_bytes(p)
			if ferr != .None {
				return fail(p, &out, ferr)
			}
			out.data = fallback_data
		}
	} else {
		other_data, oerr := decode_read_bytes(p)
		if oerr != .None {
			return fail(p, &out, oerr)
		}
		out.data = other_data
	}
	decode_log_fast_seen(&seen, &hint, 2)
	matched, oerr := decode_log_fast_options(p, &out, &seen, &hint)
	if oerr != .None {
		return fail(p, &out, oerr)
	}
	if !matched {
		return handover(p, &out, seen, first, hint)
	}
	if !decode_fast_key(p, false, "removed") {
		return handover(p, &out, seen, first, hint)
	}
	removed, bool_ok := decode_fast_bool(p)
	if !bool_ok {
		slow_removed, rerr := decode_read_bool(p)
		if rerr != .None {
			return fail(p, &out, rerr)
		}
		out.removed = slow_removed
	} else {
		out.removed = removed
	}
	decode_log_fast_seen(&seen, &hint, 8)
	pos := p.cursor.pos
	if pos >= len(p.cursor.src) || p.cursor.src[pos] != '}' {
		return handover(p, &out, seen, first, hint)
	}
	p.cursor.pos = pos + 1
	if p.cursor.depth > 0 {
		p.cursor.depth -= 1
	}
	return out, true, .None
}

// decode_read_address_into reads an address directly into out.
@(private, require_results)
decode_read_address_into :: #force_inline proc(p: ^Decode_Parser, out: ^types.Address) -> Decode_Error {
	if p.cursor.pos < len(p.cursor.src) && p.cursor.src[p.cursor.pos] == '"' {
		if decode_raw_address(p, out) {
			return .None
		}
	}
	kind, kerr := decode_peek(p)
	if kerr != .None {
		return kerr
	}
	v, err := decode_read_address_kind(p, kind)
	if err == .None {
		out^ = v
	}
	return err
}

// decode_topics_fast reads a compact array of canonical hashes into exact storage.
// Any other shape restores the cursor and lets the general array reader handle it.
@(private, require_results)
decode_topics_fast :: proc(p: ^Decode_Parser) -> (out: []types.Hash, handled: bool, err: Decode_Error) {
	c := &p.cursor
	src := c.src
	n := len(src)
	pos := c.pos
	if pos >= n || src[pos] != '[' {
		return nil, false, .None
	}
	max_depth := c.max_depth
	if max_depth == 0 {
		max_depth = njson.DEFAULT_MAX_DEPTH
	}
	if c.depth >= max_depth {
		return nil, false, .None
	}
	q := pos + 1
	if q < n && src[q] == ']' {
		c.pos = q + 1
		return nil, true, .None
	}
	count := 0
	for {
		if q + 67 >= n || src[q] != '"' || src[q + 67] != '"' {
			return nil, false, .None
		}
		count += 1
		q += 68
		if q >= n {
			return nil, false, .None
		}
		if src[q] == ']' {
			q += 1
			break
		}
		if src[q] != ',' {
			return nil, false, .None
		}
		q += 1
	}
	buf, aerr := non_zero_make([]types.Hash, count, p.allocator)
	if aerr != nil {
		return nil, true, Decode_Error.Allocation_Failed
	}
	c.pos = pos + 1
	for i in 0 ..< count {
		if !decode_raw_hash(p, &buf[i]) {
			delete(buf, p.allocator)
			c.pos = pos
			return nil, false, .None
		}
		if i + 1 < count {
			if c.pos >= n || src[c.pos] != ',' {
				delete(buf, p.allocator)
				c.pos = pos
				return nil, false, .None
			}
			c.pos += 1
		}
	}
	if c.pos >= n || src[c.pos] != ']' {
		delete(buf, p.allocator)
		c.pos = pos
		return nil, false, .None
	}
	c.pos += 1
	return buf, true, .None
}

// decode_fast_bool reads a compact JSON boolean and advances past it.
// #no_bounds_check proof: each branch checks pos+lit_len <= len(src) first.
@(private, require_results)
decode_fast_bool :: #force_inline proc(p: ^Decode_Parser) -> (value: bool, ok: bool) #no_bounds_check {
	c := &p.cursor
	src := c.src
	pos := c.pos
	if pos + 5 <= len(src) && src[pos] == 'f' && src[pos + 1] == 'a' &&
		src[pos + 2] == 'l' && src[pos + 3] == 's' && src[pos + 4] == 'e' {
		c.pos = pos + 5
		return false, true
	}
	if pos + 4 <= len(src) && src[pos] == 't' && src[pos + 1] == 'r' &&
		src[pos + 2] == 'u' && src[pos + 3] == 'e' {
		c.pos = pos + 4
		return true, true
	}
	return false, false
}
