// Scalar scanning and filtering: plain scalars with multiline folding,
// single/double quoted scalars with strict escape validation, and literal/folded
// block scalars. Zero-copy views are used whenever no filtering is needed.
package yaml

import "base:intrinsics"
import "core:simd"

Scalar_Result :: struct {
	text:     string,
	style:    Scalar_Style,
	adjacent: bool,
	ok:       bool,
}

Fast_Plain :: struct {
	text:           string,
	stop_off:       int,
	colon_off:      int,
	stopped_colon:  bool,
	stopped_comment: bool,
}

@(private, require_results)
fast_plain_start :: #force_inline proc(c: u8) -> bool {
	if c <= ' ' || c >= 0x7F {
		return false
	}
	switch c {
	case ',', '[', ']', '{', '}', '#', '&', '*', '!', '|', '>', '\'', '"', '%', '@', '`', '-', '?', ':':
		return false
	}
	return true
}

// scan_plain_line_fast scans a single-line block plain scalar with no
// properties. It returns can_fast=false whenever multiline folding, UTF-8, or
// control-character validation is needed, leaving the parser untouched.
@(private)
FAST_INDICES_16 :: simd.u8x16{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}
@(private)
FAST_SENTINEL_16 :: simd.u8x16{255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255}

@(private, require_results)
scan_plain_line_fast :: proc(p: ^Parser, start_off: int, base_indent: int) -> (res: Fast_Plain, can_fast: bool) {
	src := p.src
	n := len(src)
	off := start_off
	end := start_off
	for off < n {
		when simd.HAS_HARDWARE_SIMD {
			// Hot path: off + 16 <= n proves the unaligned 16-byte read stays
			// inside src; the load is read-only and src outlives parse.
			if off + 16 <= n {
				v := intrinsics.unaligned_load(cast(^simd.u8x16)raw_data(src[off:]))
				bad := simd.lanes_le(v, simd.u8x16(0x20)) | simd.lanes_ge(v, simd.u8x16(0x7F)) |
					simd.lanes_eq(v, simd.u8x16(':')) | simd.lanes_eq(v, simd.u8x16('#'))
				if simd.reduce_or(bad) == 0 {
					off += 16
					end = off
					continue
				}
				sel := simd.select(bad, FAST_INDICES_16, FAST_SENTINEL_16)
				k := int(simd.reduce_min(sel))
				if k > 0 {
					off += k
					end = off
					continue
				}
			}
		}
		c := src[off]
		if c > ' ' && c < 0x7F {
			if c == ':' {
				nx := src[off + 1] if off + 1 < n else u8(0)
				if nx == 0 || is_white(nx) || is_break(nx) {
					res.stopped_colon = true
					res.colon_off = off
					res.stop_off = off
					res.text = src[start_off:end]
					return res, true
				}
				off += 1
				end = off
				continue
			}
			if c == '#' && off > start_off && is_white(src[off - 1]) {
				res.stopped_comment = true
				res.stop_off = off
				res.text = src[start_off:end]
				return res, true
			}
			off += 1
			end = off
			continue
		}
		if c == ' ' || c == '\t' {
			off += 1
			continue
		}
		if is_break(c) {
			j := off
			if src[j] == '\r' {
				j += 1
				if j < n && src[j] == '\n' {
					j += 1
				}
			} else {
				j += 1
			}
			for j < n && is_break(src[j]) {
				if src[j] == '\r' {
					j += 1
					if j < n && src[j] == '\n' {
						j += 1
					}
				} else {
					j += 1
				}
			}
			spaces := 0
			for j < n && src[j] == ' ' {
				j += 1
				spaces += 1
			}
			if j < n && spaces > base_indent {
				return {}, false
			}
			if j < n && src[j] == '#' {
				return {}, false
			}
			res.stop_off = off
			res.text = src[start_off:end]
			return res, true
		}
		return {}, false
	}
	res.stop_off = off
	res.text = src[start_off:end]
	return res, true
}

@(private, require_results)
scan_plain_block_segment :: proc(p: ^Parser, start, off_in: int, end: ^int) -> (off: int, ok: bool) {
	src := p.src
	src_len := len(src)
	off = off_in
	for off < src_len {
		c := src[off]
		if c > ' ' && c < 0x7F {
			if c == ':' {
				nx := src[off + 1] if off + 1 < src_len else u8(0)
				if nx == 0 || is_white(nx) || is_break(nx) {
					break
				}
			} else if c == '#' && off > start && is_white(src[off - 1]) {
				break
			}
			off += 1
			end^ = off
			continue
		}
		if c == ' ' || c == '\t' {
			off += 1
			continue
		}
		if is_break(c) {
			break
		}
		if c < 0x20 || c == 0x7F {
			p.off = off
			p_fail_at(p, .Syntax, off, "Invalid character")
			return off, false
		}
		next, code := validate_char_step(src, off)
		if code != .None {
			p.off = off
			p_fail_at(p, code, off, "Invalid character")
			return off, false
		}
		off = next
		end^ = off
	}
	return off, true
}

@(private, require_results)
scan_plain_flow_segment :: proc(p: ^Parser, start, off_in: int, end: ^int) -> (off: int, ok: bool) {
	src := p.src
	src_len := len(src)
	off = off_in
	for off < src_len {
		c := src[off]
		if c > ' ' && c < 0x7F && c != ':' && c != '#' && !is_flow(c) {
			off += 1
			end^ = off
			continue
		}
		if c == ' ' || c == '\t' {
			off += 1
			continue
		}
		if is_break(c) {
			break
		}
		if c == '#' {
			if off > start && is_white(src[off - 1]) {
				break
			}
			off += 1
			end^ = off
			continue
		}
		if is_flow(c) {
			break
		}
		if c == ':' {
			nx := src[off + 1] if off + 1 < src_len else u8(0)
			if nx == 0 || is_blank(nx) || is_flow(nx) {
				break
			}
			off += 1
			end^ = off
			continue
		}
		if c < 0x20 || c == 0x7F {
			p.off = off
			p_fail_at(p, .Syntax, off, "Invalid character")
			return off, false
		}
		next, code := validate_char_step(src, off)
		if code != .None {
			p.off = off
			p_fail_at(p, code, off, "Invalid character")
			return off, false
		}
		off = next
		end^ = off
	}
	return off, true
}

@(private, require_results)
plain_flow_continuation :: proc(
	p: ^Parser,
	save_off: int,
	save_line: u32,
	save_line_start: int,
) -> (next_off: int, keep: bool, ok: bool) {
	src := p.src
	n := len(src)
	off := p.off
	saw_comment := false
	for off < n {
		for off < n && is_white(src[off]) {
			off += 1
		}
		p.off = off
		if off < n && src[off] == '#' {
			if !scan_comment(p) {
				return 0, false, false
			}
			saw_comment = true
			off = p.off
		}
		if off < n && is_break(src[off]) {
			p.off = off
			p_consume_break(p)
			off = p.off
			continue
		}
		break
	}
	if saw_comment || off >= n {
		p.off = save_off
		p.line = save_line
		p.line_start = save_line_start
		return 0, false, true
	}
	nc := src[off]
	if is_flow(nc) || (nc == ':' && (off + 1 >= n || is_blank(src[off + 1]))) {
		p.off = save_off
		p.line = save_line
		p.line_start = save_line_start
		return 0, false, true
	}
	p.off = off
	return off, true, true
}

@(private, require_results)
plain_block_continuation :: proc(
	p: ^Parser,
	save_off: int,
	save_line: u32,
	save_line_start: int,
	base_indent: int,
) -> (next_off: int, keep: bool, ok: bool) {
	src := p.src
	n := len(src)
	off := p.off
	for off < n && is_break(src[off]) {
		p.off = off
		p_consume_break(p)
		off = p.off
	}
	spaces := 0
	for off < n && src[off] == ' ' {
		off += 1
		spaces += 1
	}
	if off >= n || spaces <= base_indent {
		p.off = save_off
		p.line = save_line
		p.line_start = save_line_start
		return 0, false, true
	}
	p.off = off
	if p.off == p.line_start && (is_doc_start_at(src, p.off) || is_doc_end_at(src, p.off)) {
		p.off = save_off
		p.line = save_line
		p.line_start = save_line_start
		return 0, false, true
	}
	return off, true, true
}

@(private, require_results)
scan_plain_scalar :: proc(p: ^Parser, flow: bool, base_indent: int) -> (Scalar_Result, bool) {
	start := p.off
	start_line := p.line
	end := p.off
	src := p.src
	off := p.off
	for {
		if flow {
			seg_off, seg_ok := scan_plain_flow_segment(p, start, off, &end)
			if !seg_ok {
				return {}, false
			}
			off = seg_off
		} else {
			seg_off, seg_ok := scan_plain_block_segment(p, start, off, &end)
			if !seg_ok {
				return {}, false
			}
			off = seg_off
		}
		p.off = off
		if off >= len(src) || !is_break(src[off]) {
			break
		}
		save_off := p.off
		save_line := p.line
		save_line_start := p.line_start
		p_consume_break(p)
		off = p.off
		if flow {
			next_off, keep, cok := plain_flow_continuation(p, save_off, save_line, save_line_start)
			if !cok {
				return {}, false
			}
			if !keep {
				break
			}
			off = next_off
			continue
		}
		next_off, keep, cok := plain_block_continuation(p, save_off, save_line, save_line_start, base_indent)
		if !cok {
			return {}, false
		}
		if !keep {
			break
		}
		off = next_off
	}
	raw := src[start:end]
	text := raw
	if p.line != start_line {
		ftext, fok := filter_flow_scalar(p, raw, .Plain)
		if !fok {
			return {}, false
		}
		text = ftext
	}
	return Scalar_Result{text = text, style = .Plain, adjacent = false, ok = true}, true
}

@(private, require_results)
scan_double_escape :: proc(p: ^Parser) -> bool {
	esc_off := p.off
	esc_line := p.line
	esc_col := p_col(p)
	p.off += 1
	if p_eof(p) {
		p_set_error(p, .Escape, esc_line, esc_col, esc_off, "Invalid escape sequence")
		return false
	}
	e := p.src[p.off]
	switch e {
	case '0', 'a', 'b', 't', 'n', 'v', 'f', 'r', 'e', ' ', '"', '/', '\\', 'N', '_', 'L', 'P', '\t':
		p.off += 1
		return true
	case 'x', 'u', 'U':
		digits := 2 if e == 'x' else (4 if e == 'u' else 8)
		p.off += 1
		val: u32
		for _ in 0 ..< digits {
			if p_eof(p) {
				p_set_error(p, .Escape, esc_line, esc_col, esc_off, "Invalid escape sequence")
				return false
			}
			hv := hex_value(p.src[p.off])
			if hv < 0 {
				p_set_error(p, .Escape, esc_line, esc_col, esc_off, "Invalid escape sequence")
				return false
			}
			val = (val << 4) | u32(hv)
			p.off += 1
		}
		if (val >= 0xD800 && val <= 0xDFFF) || val > 0x10FFFF {
			p_set_error(p, .Escape, esc_line, esc_col, esc_off, "Invalid escape sequence")
			return false
		}
		return true
	}
	if is_break(e) {
		p_consume_break(p)
		return true
	}
	p_set_error(p, .Escape, esc_line, esc_col, esc_off, "Invalid escape sequence")
	return false
}

@(private, require_results)
check_quoted_newline :: proc(p: ^Parser, quote: u8, base_indent: int) -> bool {
	p_consume_break(p)
	if p.off == p.line_start && (is_doc_start_at(p.src, p.off) || is_doc_end_at(p.src, p.off)) {
		p_fail(p, .Syntax, "Document marker inside quoted scalar")
		return false
	}
	i := 0
	for p.off + i < len(p.src) && p.src[p.off + i] == ' ' {
		i += 1
	}
	next_col := i
	next := p.src[p.off + i] if p.off + i < len(p.src) else u8(0)
	if next_col <= base_indent && next != 0 && !is_break(next) && next != quote {
		if next == '\t' {
			p_fail_at(p, .Indent, p.off + i, "Tab used for indentation")
		} else {
			p_fail_at(p, .Syntax, p.off + i, "Invalid indentation in multiline scalar")
		}
		return false
	}
	return true
}

@(private, require_results)
scan_quoted_scalar :: proc(p: ^Parser, single: bool, base_indent: int) -> (Scalar_Result, bool) {
	quote := u8('\'') if single else u8('"')
	p.off += 1
	content_start := p.off
	saw_break := false
	needs_filter := false
	for {
		if p_eof(p) {
			p_fail(p, .Syntax, "Unterminated quoted scalar")
			return {}, false
		}
		c := p.src[p.off]
		if c == quote {
			if single && p_peek(p, 1) == '\'' {
				needs_filter = true
				p.off += 2
				continue
			}
			raw_end := p.off
			p.off += 1
			if p.off < len(p.src) && p.src[p.off] == '#' {
				p_fail(p, .Syntax, "Comment must be preceded by whitespace")
				return {}, false
			}
			style := Scalar_Style.Single if single else Scalar_Style.Double
			text := p.src[content_start:raw_end]
			if needs_filter || saw_break {
				ftext, fok := filter_flow_scalar(p, text, style)
				if !fok {
					return {}, false
				}
				text = ftext
			}
			return Scalar_Result{text = text, style = style, adjacent = true, ok = true}, true
		}
		if c == '\\' && !single {
			needs_filter = true
			if !scan_double_escape(p) {
				return {}, false
			}
			continue
		}
		if is_break(c) {
			saw_break = true
			if !check_quoted_newline(p, quote, base_indent) {
				return {}, false
			}
			continue
		}
		if c < 0x80 {
			if !is_valid_ascii_nb(c) || c == 0x7F {
				p_fail(p, .Syntax, "Invalid character")
				return {}, false
			}
			p.off += 1
		} else {
			next, code := validate_char_step(p.src, p.off)
			if code != .None {
				p_fail(p, code, "Invalid character")
				return {}, false
			}
			p.off = next
		}
	}
}

@(private, require_results)
scan_block_scalar_header :: proc(p: ^Parser) -> (chomp: Chomp, explicit_indent: int, ok: bool) {
	chomp = .Clip
	seen_blank := false
	for p.off < len(p.src) && !is_break(p.src[p.off]) {
		c := p.src[p.off]
		if c == '-' {
			chomp = .Strip
			p.off += 1
		} else if c == '+' {
			chomp = .Keep
			p.off += 1
		} else if c >= '1' && c <= '9' {
			explicit_indent = int(c - '0')
			p.off += 1
		} else if is_white(c) {
			seen_blank = true
			p.off += 1
		} else if c == '#' {
			if !seen_blank {
				p_fail(p, .Syntax, "Comment must be preceded by whitespace")
				return .Clip, 0, false
			}
			if !scan_comment(p) {
				return .Clip, 0, false
			}
			break
		} else {
			break
		}
	}
	if p.off < len(p.src) && !is_break(p.src[p.off]) {
		p_fail(p, .Syntax, "Invalid block scalar header")
		return .Clip, 0, false
	}
	if p.off < len(p.src) {
		p_consume_break(p)
	}
	return chomp, explicit_indent, true
}

@(private, require_results)
detect_block_scalar_indent :: proc(p: ^Parser, base_indent, explicit_indent: int) -> (block_indent: int, ok: bool) {
	base := base_indent if base_indent >= 0 else 0
	block_indent = base + explicit_indent if explicit_indent > 0 else base_indent + 1
	if explicit_indent != 0 {
		return block_indent, true
	}
	save_off := p.off
	save_line := p.line
	save_line_start := p.line_start
	max_empty_spaces := 0
	found_content := false
	for p.off < len(p.src) {
		spaces := 0
		for p.off < len(p.src) && p.src[p.off] == ' ' {
			p.off += 1
			spaces += 1
		}
		if p.off < len(p.src) && is_break(p.src[p.off]) {
			if spaces > max_empty_spaces {
				max_empty_spaces = spaces
			}
			p_consume_break(p)
			continue
		}
		if p_eof(p) {
			break
		}
		if spaces > base_indent {
			block_indent = spaces
			found_content = true
		}
		break
	}
	p.off = save_off
	p.line = save_line
	p.line_start = save_line_start
	if found_content && max_empty_spaces > block_indent {
		p_fail(p, .Syntax, "Leading spaces exceed content indentation")
		return 0, false
	}
	return block_indent, true
}

@(private)
block_scalar_consume_line :: proc(p: ^Parser, first_line: bool, leading: ^int, trailing: ^int, has_break: bool) {
	if first_line {
		leading^ += 1
	} else {
		trailing^ += 1
	}
	if has_break {
		p_consume_break(p)
	}
}

@(private, require_results)
scan_block_scalar_body :: proc(
	p: ^Parser,
	block_indent: int,
) -> (content_start, content_end, leading_breaks, trailing_breaks: int, ok: bool) {
	first_line := true
	for p.off < len(p.src) {
		indent_spaces := 0
		for p.off < len(p.src) && p.src[p.off] == ' ' && indent_spaces < block_indent {
			p.off += 1
			indent_spaces += 1
		}
		if indent_spaces < block_indent {
			if p_eof(p) || is_break(p.src[p.off]) {
				block_scalar_consume_line(p, first_line, &leading_breaks, &trailing_breaks, p.off < len(p.src))
				continue
			}
			if p.src[p.off] == '	' {
				p_fail(p, .Indent, "Tab used as indentation")
				return 0, 0, 0, 0, false
			}
			if indent_spaces == 0 && (is_doc_start_at(p.src, p.off) || is_doc_end_at(p.src, p.off)) {
				break
			}
			p.off -= indent_spaces
			break
		}
		if p.off == p.line_start && (is_doc_start_at(p.src, p.off) || is_doc_end_at(p.src, p.off)) {
			p.off -= indent_spaces
			break
		}
		if p.off < len(p.src) && is_break(p.src[p.off]) {
			block_scalar_consume_line(p, first_line, &leading_breaks, &trailing_breaks, true)
			continue
		}
		if p_eof(p) {
			break
		}
		line_start_off := p.off
		has_content := false
		for p.off < len(p.src) && !is_break(p.src[p.off]) {
			c := p.src[p.off]
			if c != ' ' {
				has_content = true
			}
			if c < 0x80 {
				if !is_valid_ascii_nb(c) || c == 0x7F {
					p_fail(p, .Syntax, "Invalid character")
					return 0, 0, 0, 0, false
				}
				p.off += 1
			} else {
				next, code := validate_char_step(p.src, p.off)
				if code != .None {
					p_fail(p, code, "Invalid character")
					return 0, 0, 0, 0, false
				}
				p.off = next
			}
		}
		if !has_content && first_line {
			leading_breaks += 1
			if p.off < len(p.src) && is_break(p.src[p.off]) {
				p_consume_break(p)
			}
			continue
		}
		trailing_breaks = 0
		if first_line {
			content_start = line_start_off - block_indent
			first_line = false
		}
		content_end = p.off
		if p.off < len(p.src) && is_break(p.src[p.off]) {
			trailing_breaks = 1
			p_consume_break(p)
		} else if p_eof(p) {
			trailing_breaks = 1
		}
	}
	if first_line {
		trailing_breaks = leading_breaks
		leading_breaks = 0
		content_start = 0
		content_end = 0
	}
	return content_start, content_end, leading_breaks, trailing_breaks, true
}

@(private, require_results)
scan_block_scalar :: proc(p: ^Parser, literal: bool, base_indent: int) -> (Scalar_Result, bool) {
	p.off += 1
	chomp, explicit_indent, hok := scan_block_scalar_header(p)
	if !hok {
		return {}, false
	}
	block_indent, dok := detect_block_scalar_indent(p, base_indent, explicit_indent)
	if !dok {
		return {}, false
	}
	content_start, content_end, leading, trailing, bok := scan_block_scalar_body(p, block_indent)
	if !bok {
		return {}, false
	}
	raw := p.src[content_start:content_end] if content_end > content_start else ""
	text, fok := filter_block_scalar(p, raw, !literal, chomp, block_indent, leading, trailing)
	if !fok {
		return {}, false
	}
	style := Scalar_Style.Literal if literal else Scalar_Style.Folded
	return Scalar_Result{text = text, style = style, adjacent = false, ok = true}, true
}
