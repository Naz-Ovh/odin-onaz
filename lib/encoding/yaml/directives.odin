// YAML directives and document marker/BOM recognition.
package yaml

import "core:bytes"

@(private, require_results)
scan_comment :: proc(p: ^Parser) -> bool {
	if p_eof(p) || p.src[p.off] != '#' {
		return true
	}
	start := p.off + 1
	// Safe: read-only byte view for the SIMD line-end search; string is alive.
	rest := transmute([]u8)p.src[start:]
	nl := bytes.index_byte(rest, '\n')
	cr := bytes.index_byte(rest, '\r')
	end := len(rest)
	if nl >= 0 && nl < end { end = nl }
	if cr >= 0 && cr < end { end = cr }
	stop := start + end
	p.off = start
	for p.off < stop {
		next, ok := p_scan_char_validate(p, p.off)
		if !ok {
			return false
		}
		p.off = next
	}
	return true
}

@(private, require_results)
scan_directive_token :: proc(p: ^Parser) -> (token: string, ok: bool) {
	start := p.off
	for p.off < len(p.src) {
		c := p.src[p.off]
		if is_blank(c) || c == 0 {
			break
		}
		if c < 0x80 {
			if !is_valid_ascii_nb(c) {
				p_fail(p, .Syntax, "Invalid character")
				return "", false
			}
			p.off += 1
		} else {
			next, vok := p_scan_char_validate(p, p.off)
			if !vok {
				return "", false
			}
			p.off = next
		}
	}
	return p.src[start:p.off], true
}

@(private, require_results)
finish_directive_line :: proc(p: ^Parser) -> bool {
	p_skip_inline_ws(p)
	if p.off < len(p.src) && p.src[p.off] == '#' {
		if !scan_comment(p) {
			return false
		}
	}
	if p.off < len(p.src) && !is_break(p.src[p.off]) {
		p_fail(p, .Syntax, "Extra content after directive")
		return false
	}
	if p.off < len(p.src) {
		p_consume_break(p)
	}
	return true
}

@(private, require_results)
parse_yaml_directive :: proc(p: ^Parser) -> bool {
	if p.doc_yaml_seen {
		p_fail(p, .Syntax, "Duplicate YAML directive")
		return false
	}
	p.doc_yaml_seen = true
	p_skip_inline_ws(p)
	major, minor: u32
	major_digits, minor_digits := 0, 0
	for p.off < len(p.src) && is_digit(p.src[p.off]) {
		if major <= 255 {
			major = major * 10 + u32(p.src[p.off] - '0')
		}
		major_digits += 1
		p.off += 1
	}
	if p_eof(p) || p.src[p.off] != '.' || major_digits == 0 {
		p_fail(p, .Syntax, "Invalid YAML version")
		return false
	}
	p.off += 1
	for p.off < len(p.src) && is_digit(p.src[p.off]) {
		if minor <= 255 {
			minor = minor * 10 + u32(p.src[p.off] - '0')
		}
		minor_digits += 1
		p.off += 1
	}
	if minor_digits == 0 || major != 1 || minor > 255 {
		p_fail(p, .Syntax, "Invalid YAML version")
		return false
	}
	if p.off < len(p.src) && p.src[p.off] == '#' {
		p_fail(p, .Syntax, "Comment must be preceded by whitespace")
		return false
	}
	return finish_directive_line(p)
}

@(private, require_results)
parse_tag_directive :: proc(p: ^Parser) -> bool {
	p_skip_inline_ws(p)
	handle, hok := scan_directive_token(p)
	if !hok {
		return false
	}
	p_skip_inline_ws(p)
	prefix, pok := scan_directive_token(p)
	if !pok {
		return false
	}
	if p.doc_tag_count >= MAX_TAG_DIRECTIVES {
		p_fail(p, .Limit, "Too many tag directives")
		return false
	}
	if p.tree.tags.allocator.procedure == nil {
		arr, terr := make([dynamic]Tag_Directive, 0, 4, p.tree.allocator)
		if terr != nil {
			p_fail(p, .No_Mem, "Out of memory")
			return false
		}
		p.tree.tags = arr
	}
	_, aerr := append(&p.tree.tags, Tag_Directive{handle = handle, prefix = prefix})
	if aerr != nil {
		p_fail(p, .No_Mem, "Out of memory")
		return false
	}
	p.doc_tag_count += 1
	return finish_directive_line(p)
}

@(private, require_results)
parse_directive_line :: proc(p: ^Parser) -> bool {
	if p.content_seen {
		p_fail(p, .Syntax, "Directive after content requires '...'")
		return false
	}
	p.off += 1
	name, ok := scan_directive_token(p)
	if !ok {
		return false
	}
	switch name {
	case "YAML":
		return parse_yaml_directive(p)
	case "TAG":
		return parse_tag_directive(p)
	}
	for p.off < len(p.src) && !is_break(p.src[p.off]) {
		next, vok := p_scan_char_validate(p, p.off)
		if !vok {
			return false
		}
		p.off = next
	}
	if p.off < len(p.src) {
		p_consume_break(p)
	}
	return true
}

@(private, require_results)
is_doc_start_at :: proc(src: string, idx: int) -> bool {
	if idx + 2 >= len(src) {
		return false
	}
	if src[idx] != '-' || src[idx + 1] != '-' || src[idx + 2] != '-' {
		return false
	}
	if idx + 3 >= len(src) {
		return true
	}
	c := src[idx + 3]
	return c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

@(private, require_results)
is_doc_end_at :: proc(src: string, idx: int) -> bool {
	if idx + 2 >= len(src) {
		return false
	}
	if src[idx] != '.' || src[idx + 1] != '.' || src[idx + 2] != '.' {
		return false
	}
	if idx + 3 >= len(src) {
		return true
	}
	c := src[idx + 3]
	return c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

@(private, require_results)
is_bom_at_off :: proc(src: string, idx: int) -> bool {
	return idx + 2 < len(src) && src[idx] == 0xEF && src[idx + 1] == 0xBB && src[idx + 2] == 0xBF
}

@(private)
maybe_skip_bom_at_line_start :: proc(p: ^Parser) -> bool {
	if p.off != p.line_start || !is_bom_at_off(p.src, p.off) {
		return false
	}
	after := p.off + 3
	allowed := !p.content_seen
	if !allowed && after + 2 < len(p.src) {
		if p.src[after] == '-' && p.src[after + 1] == '-' && p.src[after + 2] == '-' {
			if after + 3 >= len(p.src) || is_blank(p.src[after + 3]) {
				allowed = true
			}
		}
	}
	if !allowed {
		return false
	}
	p.off = after
	p.line_start = after
	return true
}
