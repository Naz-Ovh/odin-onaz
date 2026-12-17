// TOML key segment and dotted key-path parser (bare keys and single-line
// quoted keys, depth-checked against Options.max_depth).
package toml

@(private, require_results)
parse_key_segment :: proc(ps: ^Parser_State) -> (string, Status) {
	if ps.pos >= len(ps.src) {
		return "", ps_fail(ps, .Err_Syntax, ps.pos, "expected key")
	}
	c := ps.src[ps.pos]
	if c == '"' || c == '\'' {
		return parse_string(ps, false)
	}
	start := ps.pos
	for ps.pos < len(ps.src) && is_barekey(ps.src[ps.pos]) {
		ps.pos += 1
	}
	if ps.pos == start {
		return "", ps_fail(ps, .Err_Syntax, ps.pos, "expected key")
	}
	return ps.src[start:ps.pos], .Ok
}

// parse_key_path parses a dotted key into stack_buf if it fits, otherwise
// overflow_out; caller must pass a fresh dynamic slice to delete on return.
@(private, require_results)
parse_key_path :: proc(
	ps: ^Parser_State,
	stack_buf: []string,
	overflow_out: ^[dynamic]string,
) -> (
	[]string,
	Status,
) {
	count := 0
	for {
		seg, st := parse_key_segment(ps)
		if st != .Ok {
			return nil, st
		}
		if count == len(stack_buf) {
			backing := arena_backing(&ps.doc.arena)
			ov, merr := make([dynamic]string, 0, len(stack_buf) * 2, backing)
			if merr != nil {
				return nil, ps_fail(ps, .Err_Alloc, ps.pos, "out of memory")
			}
			overflow_out^ = ov
			for i in 0 ..< count {
				if _, aerr := append(overflow_out, stack_buf[i]); aerr != nil {
					return nil, ps_fail(ps, .Err_Alloc, ps.pos, "out of memory")
				}
			}
			if _, aerr := append(overflow_out, seg); aerr != nil {
				return nil, ps_fail(ps, .Err_Alloc, ps.pos, "out of memory")
			}
		} else if count > len(stack_buf) {
			if _, aerr := append(overflow_out, seg); aerr != nil {
				return nil, ps_fail(ps, .Err_Alloc, ps.pos, "out of memory")
			}
		} else {
			stack_buf[count] = seg
		}
		count += 1

		ps_skip_ws(ps)
		if ps.pos >= len(ps.src) || ps.src[ps.pos] != '.' {
			break
		}
		if ps.depth + u32(count) >= ps.max_depth {
			return nil, ps_fail(ps, .Err_Depth, ps.pos, "key path exceeds max depth")
		}
		ps.pos += 1
		ps_skip_ws(ps)
	}
	if count > len(stack_buf) {
		return overflow_out[:], .Ok
	}
	return stack_buf[:count], .Ok
}
