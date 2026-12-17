// Scalar style heuristics, quoting rules, and literal/folded block writers
// for onaz:encoding/yaml.
package yaml

import "base:runtime"

@(private)
emit_Buffer :: struct {
	data:   []u8,
	len:    int,
	cap:    int,
	failed: bool,
	alloc:  runtime.Allocator,
}

@(private)
emit_buf_grow :: proc(b: ^emit_Buffer, need: int) -> bool {
	new_cap := b.cap
	if new_cap < 64 {
		new_cap = 64
	}
	for new_cap < need {
		new_cap *= 2
	}
	nd, err := make([]u8, new_cap, b.alloc)
	if err != nil {
		b.failed = true
		return false
	}
	if b.len > 0 {
		copy(nd[:b.len], b.data[:b.len])
	}
	if len(b.data) > 0 {
		delete(b.data, b.alloc)
	}
	b.data = nd
	b.cap = new_cap
	return true
}

@(private, require_results)
emit_buf_init :: proc(b: ^emit_Buffer, cap_in: int, alloc: runtime.Allocator) -> bool {
	cap_n := cap_in
	if cap_n < 64 {
		cap_n = 64
	}
	data, err := make([]u8, cap_n, alloc)
	if err != nil {
		return false
	}
	b.data = data
	b.len = 0
	b.cap = cap_n
	b.alloc = alloc
	return true
}

@(private)
emit_buf_byte :: #force_inline proc(b: ^emit_Buffer, c: u8) {
	if b.len >= b.cap {
		if !emit_buf_grow(b, b.len + 1) {
			return
		}
	}
	b.data[b.len] = c
	b.len += 1
}

@(private)
emit_buf_string :: #force_inline proc(b: ^emit_Buffer, s: string) {
	n := len(s)
	if n == 0 {
		return
	}
	if b.len + n > b.cap {
		if !emit_buf_grow(b, b.len + n) {
			return
		}
	}
	if n <= 32 {
		for i := 0; i < n; i += 1 {
			b.data[b.len + i] = s[i]
		}
	} else {
		copy(b.data[b.len : b.len + n], s)
	}
	b.len += n
}

@(private)
emit_buf_bytes :: proc(b: ^emit_Buffer, s: []u8) {
	n := len(s)
	if n == 0 {
		return
	}
	if b.len + n > b.cap {
		if !emit_buf_grow(b, b.len + n) {
			return
		}
	}
	copy(b.data[b.len : b.len + n], s)
	b.len += n
}

@(private)
emit_SPACES :: "                                                                "

@(private)
emit_State :: struct {
	b:     emit_Buffer,
	opts:  Emit_Opts,
	t:     ^Tree,
	doc:   int,
	alloc: runtime.Allocator,
}

@(private, require_results)
emit_last :: proc(e: ^emit_State) -> u8 {
	n := e.b.len
	return e.b.data[n - 1] if n > 0 else 0
}

@(private, require_results)
emit_prev :: proc(e: ^emit_State) -> u8 {
	n := e.b.len
	return e.b.data[n - 2] if n > 1 else 0
}

@(private, require_results)
emit_needs_nl :: proc(e: ^emit_State) -> bool {
	return e.b.len > 0 && emit_last(e) != '\n'
}

@(private)
emit_indent :: proc(e: ^emit_State, depth: int) {
	n := depth * int(e.opts.indent)
	if n <= 0 {
		return
	}
	spaces := emit_SPACES
	if n <= len(spaces) {
		emit_buf_string(&e.b, spaces[:n])
		return
	}
	rem := n
	for rem > 0 {
		chunk := min(rem, len(spaces))
		emit_buf_string(&e.b, spaces[:chunk])
		rem -= chunk
	}
}

@(private, require_results)
emit_trailing_breaks :: proc(s: string) -> int {
	n := 0
	for i := len(s) - 1; i >= 0 && is_break(s[i]); i -= 1 {
		n += 1
	}
	return n
}

@(private, require_results)
emit_leading_breaks :: proc(s: string) -> int {
	n := 0
	for n < len(s) && is_break(s[n]) {
		n += 1
	}
	return n
}

@(private, require_results)
emit_needs_structural_quoting :: proc(s: string, canonical: bool) -> bool {
	if len(s) == 0 {
		return true
	}
	first := s[0]
	second := s[1] if len(s) > 1 else u8(0)
	if is_white(first) || is_white(s[len(s) - 1]) {
		return true
	}
	if is_flow(first) {
		return true
	}
	if (first == '-' || first == ':' || first == '?') && is_blankz(second) {
		return true
	}
	if len(s) >= 3 && (s[:3] == "---" || s[:3] == "...") && (canonical || len(s) == 3 || is_blankz(s[3])) {
		return true
	}
	switch first {
	case '#', '&', '*', '!', '|', '>', '\'', '"', '%', '@', '`':
		return true
	}
	if s[len(s) - 1] == ':' {
		return true
	}
	for i in 0 ..< len(s) {
		c := s[i]
		if is_break(c) || c == 0x7F || (c < 0x20 && c != '\t') {
			return true
		}
		if c == '#' && i > 0 && is_white(s[i - 1]) {
			return true
		}
		if c == ':' && i + 1 < len(s) && is_white(s[i + 1]) {
			return true
		}
	}
	return false
}

@(private, require_results)
emit_plain_simple_ok :: #force_inline proc(s: string, canonical: bool) -> bool {
	n := len(s)
	if n == 0 {
		return false
	}
	first := s[0]
	if first <= ' ' || first >= 0x7F {
		return false
	}
	if is_flow(first) {
		return false
	}
	switch first {
	case '#', '&', '*', '!', '|', '>', '\'', '"', '%', '@', '`':
		return false
	}
	second := s[1] if n > 1 else u8(0)
	if (first == '-' || first == ':' || first == '?') && is_blankz(second) {
		return false
	}
	if n >= 3 && (s[:3] == "---" || s[:3] == "...") && (canonical || n == 3 || is_blankz(s[3])) {
		return false
	}
	last := s[n - 1]
	if last <= ' ' || last >= 0x7F || last == ':' {
		return false
	}
	for i := 1; i < n - 1; i += 1 {
		c := s[i]
		if c <= ' ' || c >= 0x7F || c == ':' || c == '#' {
			return false
		}
	}
	return true
}

@(private, require_results)
emit_needs_structural_quoting_key :: proc(s: string, canonical: bool) -> bool {
	if len(s) == 0 {
		return true
	}
	first := s[0]
	second := s[1] if len(s) > 1 else u8(0)
	if is_white(first) || is_white(s[len(s) - 1]) {
		return true
	}
	if is_flow(first) {
		return true
	}
	if (first == '-' || first == '?' || first == ':') && is_blankz(second) && !(first == ':' && len(s) == 1) {
		return true
	}
	if len(s) >= 3 && (s[:3] == "---" || s[:3] == "...") && (canonical || len(s) == 3 || is_blankz(s[3])) {
		return true
	}
	switch first {
	case '#', '&', '*', '!', '|', '>', '\'', '"', '%', '@', '`':
		return true
	}
	for i in 0 ..< len(s) {
		c := s[i]
		if is_break(c) || c == 0x7F || (c < 0x20 && c != '\t') {
			return true
		}
		if c == '#' && i > 0 && is_white(s[i - 1]) {
			return true
		}
		if c == ':' && i + 1 < len(s) && is_white(s[i + 1]) {
			return true
		}
	}
	return false
}

@(private, require_results)
emit_needs_quoting_key :: proc(s: string, tag_len: u32, canonical: bool) -> bool {
	if emit_needs_structural_quoting_key(s, canonical) {
		return true
	}
	if tag_len == 0 && resolve_plain_scalar(s) != .String {
		return true
	}
	return false
}

@(private, require_results)
emit_needs_quoting_ex :: proc(s: string, tag_len: u32, canonical: bool) -> bool {
	if emit_needs_structural_quoting(s, canonical) {
		return true
	}
	if tag_len == 0 && resolve_plain_scalar(s) != .String {
		return true
	}
	return false
}

@(private, require_results)
emit_can_be_single :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		c := s[i]
		if c < 0x20 && c != '\t' && c != '\n' && c != '\r' {
			return false
		}
	}
	return true
}

@(private)
emit_write_unicode_escape :: proc(e: ^emit_State, cp: rune) {
	hex := "0123456789ABCDEF"
	c := u32(cp)
	if c <= 0xFFFF {
		buf := [6]u8{'\\', 'u', hex[(c >> 12) & 0xF], hex[(c >> 8) & 0xF], hex[(c >> 4) & 0xF], hex[c & 0xF]}
		emit_buf_bytes(&e.b, buf[:])
		return
	}
	buf := [10]u8{
		'\\', 'U',
		hex[(c >> 28) & 0xF], hex[(c >> 24) & 0xF],
		hex[(c >> 20) & 0xF], hex[(c >> 16) & 0xF],
		hex[(c >> 12) & 0xF], hex[(c >> 8) & 0xF],
		hex[(c >> 4) & 0xF], hex[c & 0xF],
	}
	emit_buf_bytes(&e.b, buf[:])
}

@(private, require_results)
emit_write_escape :: proc(e: ^emit_State, cp: rune) -> bool {
	c := i32(cp)
	simple := ""
	switch c {
	case 0x00: simple = `\0`
	case 0x07: simple = `\a`
	case 0x08: simple = `\b`
	case 0x09: simple = `\t`
	case 0x0A: simple = `\n`
	case 0x0B: simple = `\v`
	case 0x0C: simple = `\f`
	case 0x0D: simple = `\r`
	case 0x1B: simple = `\e`
	case 0x22: simple = `\"`
	case 0x5C: simple = `\\`
	case 0x85: simple = `\N`
	case 0xA0: simple = `\_`
	case 0x2028: simple = `\L`
	case 0x2029: simple = `\P`
	}
	if len(simple) > 0 {
		emit_buf_string(&e.b, simple)
		return true
	}
	if !is_printable(cp) || c < 0x20 {
		hex := "0123456789ABCDEF"
		if c <= 0xFF {
			buf := [4]u8{'\\', 'x', hex[(c >> 4) & 0xF], hex[c & 0xF]}
			emit_buf_bytes(&e.b, buf[:])
			return true
		}
		emit_write_unicode_escape(e, cp)
		return true
	}
	return false
}

@(private)
emit_double_quoted :: proc(e: ^emit_State, s: string) {
	emit_buf_byte(&e.b, '"')
	pos := 0
	for pos < len(s) {
		cp, consumed := utf8_decode(s[pos:])
		if consumed <= 0 || cp == CP_INVALID {
			_ = emit_write_escape(e, rune(s[pos]))
			pos += 1
			continue
		}
		if cp == '"' {
			emit_buf_string(&e.b, `\"`)
		} else if !emit_write_escape(e, cp) {
			emit_buf_string(&e.b, s[pos : pos + consumed])
		}
		pos += consumed
	}
	emit_buf_byte(&e.b, '"')
}

@(private)
emit_single_quoted :: proc(e: ^emit_State, s: string, depth: int) {
	emit_buf_byte(&e.b, '\'')
	pos := 0
	prev_was_nl := false
	for pos < len(s) {
		cp, consumed := utf8_decode(s[pos:])
		if consumed <= 0 || cp == CP_INVALID {
			emit_buf_byte(&e.b, s[pos])
			prev_was_nl = false
			pos += 1
			continue
		}
		if cp == '\'' {
			emit_buf_string(&e.b, "''")
			prev_was_nl = false
		} else if cp == '\n' {
			emit_buf_string(&e.b, "\n" if prev_was_nl else "\n\n")
			next_pos := pos + consumed
			if next_pos >= len(s) || s[next_pos] != '\n' {
				emit_indent(e, depth if depth > 0 else 1)
			}
			prev_was_nl = true
		} else {
			emit_buf_string(&e.b, s[pos : pos + consumed])
			prev_was_nl = false
		}
		pos += consumed
	}
	emit_buf_byte(&e.b, '\'')
}

@(private, require_results)
emit_block_needs_indicator :: proc(s: string, leading_breaks: int) -> bool {
	if len(s) == 0 {
		return false
	}
	pos := 0
	for pos < len(s) && is_break(s[pos]) {
		pos += 1
	}
	if pos >= len(s) {
		return false
	}
	if s[pos] == ' ' {
		return true
	}
	if pos > 0 && s[pos] == '#' {
		return true
	}
	if pos > 0 && leading_breaks == 0 {
		return true
	}
	return false
}

@(private, require_results)
emit_block_chomp_info :: proc(s: string) -> (body: string, trailing: int, keep: bool, strip: bool) {
	trailing = emit_trailing_breaks(s)
	body = s[:len(s) - trailing]
	if trailing == 0 {
		strip = true
	} else if trailing == 1 && len(body) > 0 {
		// Clip: exactly one trailing newline; one newline is added by chomp.
	} else {
		keep = true
	}
	return body, trailing, keep, strip
}

@(private)
emit_literal :: proc(e: ^emit_State, s: string, depth: int, in_map_val: bool) {
	emit_buf_byte(&e.b, '|')
	body, trailing, keep, strip := emit_block_chomp_info(s)
	leading := emit_leading_breaks(s)
	empty_content := len(body) == 0
	if emit_block_needs_indicator(s, leading) || (empty_content && keep && in_map_val) {
		emit_buf_byte(&e.b, '0' + e.opts.indent)
	}
	if strip {
		emit_buf_byte(&e.b, '-')
	} else if keep {
		emit_buf_byte(&e.b, '+')
	}
	emit_buf_byte(&e.b, '\n')

	content_depth := depth if depth > 0 else 1
	pos := 0
	for pos < len(body) {
		line_start := pos
		for pos < len(body) && !is_break(body[pos]) {
			pos += 1
		}
		if pos > line_start {
			emit_indent(e, content_depth)
			emit_buf_string(&e.b, body[line_start:pos])
		}
		if pos < len(body) {
			emit_buf_byte(&e.b, '\n')
			if body[pos] == '\r' && pos + 1 < len(body) && body[pos + 1] == '\n' {
				pos += 2
			} else {
				pos += 1
			}
		}
	}
	if keep && trailing > 1 {
		for _ in 0 ..< trailing - 1 {
			emit_buf_byte(&e.b, '\n')
		}
	}
}

@(private, require_results)
emit_line_is_more :: proc(line: string) -> bool {
	return len(line) > 0 && (line[0] == ' ' || line[0] == '\t')
}

@(private)
emit_folded :: proc(e: ^emit_State, s: string, depth: int) {
	emit_buf_byte(&e.b, '>')
	body, trailing, keep, strip := emit_block_chomp_info(s)
	leading := emit_leading_breaks(s)
	if emit_block_needs_indicator(s, leading) {
		emit_buf_byte(&e.b, '0' + e.opts.indent)
	}
	if strip {
		emit_buf_byte(&e.b, '-')
	} else if keep {
		emit_buf_byte(&e.b, '+')
	}
	emit_buf_byte(&e.b, '\n')

	content_depth := depth if depth > 0 else 1
	lead := emit_leading_breaks(body)
	for _ in 0 ..< lead {
		emit_buf_byte(&e.b, '\n')
	}
	pos := lead
	prev_more := false
	for pos < len(body) {
		line_start := pos
		for pos < len(body) && !is_break(body[pos]) {
			pos += 1
		}
		line := body[line_start:pos]
		emit_indent(e, content_depth)
		emit_buf_string(&e.b, line)
		prev_more = emit_line_is_more(line)
		if pos < len(body) {
			nl_count := 0
			for pos < len(body) && is_break(body[pos]) {
				pos += 1
				nl_count += 1
			}
			next_line_end := pos
			for next_line_end < len(body) && !is_break(body[next_line_end]) {
				next_line_end += 1
			}
			next_more := emit_line_is_more(body[pos:next_line_end])
			count := nl_count + 1 if !(prev_more || next_more) else nl_count
			for _ in 0 ..< count {
				emit_buf_byte(&e.b, '\n')
			}
		}
	}
	if keep && trailing > 1 {
		for _ in 0 ..< trailing - 1 {
			emit_buf_byte(&e.b, '\n')
		}
	}
}

@(private, require_results)
emit_plain_multiline_ok :: proc(s: string, canonical: bool) -> bool {
	if len(s) == 0 || s[0] == '\n' || s[len(s) - 1] == '\n' {
		return false
	}
	start := 0
	for i := 0; i <= len(s); i += 1 {
		if i == len(s) || s[i] == '\n' {
			line := s[start:i]
			if len(line) == 0 || is_white(line[0]) || is_white(line[len(line) - 1]) {
				return false
			}
			for j in 0 ..< len(line) {
				c := line[j]
				if c == '\t' || c < 0x20 || c == 0x7F {
					return false
				}
			}
			if emit_needs_structural_quoting(line, canonical) {
				return false
			}
			start = i + 1
		}
	}
	return true
}

@(private)
emit_plain_text :: proc(e: ^emit_State, s: string, depth: int) {
	start := 0
	for i := 0; i <= len(s); i += 1 {
		if i == len(s) || s[i] == '\n' {
			emit_buf_string(&e.b, s[start:i])
			if i == len(s) {
				break
			}
			n := 0
			for i+n < len(s) && s[i+n] == '\n' {
				n += 1
			}
			for _ in 0 ..< n + 1 {
				emit_buf_byte(&e.b, '\n')
			}
			emit_indent(e, depth)
			i += n - 1
			start = i + 1
		}
	}
}

@(private, require_results)
emit_resolve_style :: proc(e: ^emit_State, n: ^Node, depth: int, is_key: bool) -> (string, Scalar_Style, int) {
	s := n.val
	style := node_val_style(n)
	tag_len := len(n.tag)
	canonical := e.opts.style == .Canonical
	switch style {
	case .Plain:
		sk := scalar_kind_node(e.t, n)
		if len(s) == 0 && tag_len > 0 {
			// Tagged empty plain scalar: emit only its properties.
		} else if emit_plain_multiline_ok(s, canonical) && (tag_len > 0 || sk == .String) {
			// Keep multiline plain scalars in plain style.
		} else if tag_len == 0 && sk != .String {
			if sk == .Null {
				if len(s) == 0 {
					s = "null"
				}
			} else if (emit_needs_structural_quoting_key(s, canonical) if is_key else emit_needs_structural_quoting(s, canonical)) {
				style = .Double
			}
		} else if (emit_needs_quoting_key(s, u32(tag_len), canonical) if is_key else emit_needs_quoting_ex(s, u32(tag_len), canonical)) {
			style = .Double
			if len(s) >= 3 && (s[:3] == "---" || s[:3] == "...") && emit_can_be_single(s) {
				style = .Single
			}
		}
	case .Single:
		if !emit_can_be_single(s) {
			style = .Double
		}
	case .Double:
	case .Literal, .Folded:
		if canonical {
			if len(s) == 0 {
				style = .Double
			} else if !emit_node_effective_keep(e.t, n) {
				cl := len(s)
				for cl > 0 && s[cl - 1] == '\n' {
					cl -= 1
				}
				if cl > 0 && is_white(s[cl - 1]) {
					style = .Double
				}
			}
		}
	}
	return s, style, depth
}

@(private)
emit_write_scalar_text :: proc(e: ^emit_State, s: string, style: Scalar_Style, depth: int) {
	switch style {
	case .Double:
		emit_double_quoted(e, s)
	case .Single:
		emit_single_quoted(e, s, depth)
	case .Literal:
		in_map_val := emit_prev(e) == ':' && emit_last(e) == ' '
		emit_literal(e, s, depth, in_map_val)
	case .Folded:
		emit_folded(e, s, depth)
	case .Plain:
		if emit_plain_multiline_ok(s, e.opts.style == .Canonical) {
			emit_plain_text(e, s, depth)
		} else {
			emit_buf_string(&e.b, s)
		}
	}
}

@(private)
emit_scalar_node :: proc(e: ^emit_State, n: ^Node, depth: int, is_key := false) {
	if len(n.tag) == 0 && node_val_style(n) == .Plain && (n.kind == .Scalar || n.kind == .Null) {
		if emit_plain_simple_ok(n.val, e.opts.style == .Canonical) {
			emit_buf_string(&e.b, n.val)
			return
		}
	}
	s, style, d := emit_resolve_style(e, n, depth, is_key)
	emit_write_scalar_text(e, s, style, d)
}
