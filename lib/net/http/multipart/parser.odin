package multipart

// Sans-I/O incremental RFC 7578 multipart/form-data parser with zero-copy
// payload views, SIMD boundary scanning and bounded header scratch storage.

import "base:runtime"

Parser_State :: enum u8 {
	Uninit,
	Preamble,
	Boundary_Padding,
	Boundary_Close_Dash,
	Boundary_CRLF,
	Headers,
	Body,
	Done,
}

// Parser is a valid zero-init streaming multipart parser. Call parser_init to
// bind a boundary and allocator, and parser_destroy when finished.
Parser :: struct {
	allocator:          runtime.Allocator,
	limits:             Limits,
	boundary:           [dynamic]u8,
	state:              Parser_State,
	failed:             Error,
	in_part:            bool,
	carry:              [dynamic]u8,
	hdr_buf:            [dynamic]u8,
	hdr_line_len:       int,
	hdr_cr:             bool,
	headers_need_reset: bool,
	headers:            [dynamic]Header,
	meta_buf:           [dynamic]u8,
	meta:               Part_Meta,
	part_count:         int,
	part_bytes:         i64,
	pream_line_start:   bool,
}

@(private)
Step_Status :: enum {
	Continue,
	Need_More,
	Emit,
	Fail,
}

@(private)
Step_Ctx :: struct {
	input: []u8,
	pos:   int,
	ev:    Event,
}

@(private)
parser_fail :: proc(p: ^Parser, err: Error) -> Error {
	if p.failed == .None {
		p.failed = err
	}
	return p.failed
}

@(private, require_results)
body_pattern_len :: #force_inline proc "contextless" (crlf: bool, boundary_len: int) -> int {
	if crlf {
		return 4 + boundary_len
	}
	return 3 + boundary_len
}

@(private, require_results)
body_pattern_byte :: #force_inline proc "contextless" (crlf: bool, idx: int, boundary: []u8) -> u8 {
	if crlf {
		switch idx {
		case 0:
			return '\r'
		case 1:
			return '\n'
		case 2, 3:
			return '-'
		case:
			return boundary[idx - 4]
		}
	}
	switch idx {
	case 0:
		return '\n'
	case 1, 2:
		return '-'
	case:
		return boundary[idx - 3]
	}
}

// body_pattern_prefix_equal checks whether s is a prefix of one delimiter.
// Bounds: callers pass len(s) <= body_pattern_len and boundary covers indices.
@(private, require_results)
body_pattern_prefix_equal :: #force_inline proc "contextless" (s: []u8, crlf: bool, boundary: []u8) -> bool {
	for i in 0 ..< len(s) {
		if s[i] != body_pattern_byte(crlf, i, boundary) {
			return false
		}
	}
	return true
}

// body_suffix_prefix_len returns the longest suffix of buf that is a proper
// prefix of the CRLF or LF body delimiter (at most len(boundary)+3 bytes).
@(private, require_results)
body_suffix_prefix_len :: proc "contextless" (buf: []u8, boundary: []u8) -> int {
	n := len(buf)
	max_k := len(boundary) + 3
	if max_k > n {
		max_k = n
	}
	for k := max_k; k >= 1; k -= 1 {
		s := buf[n - k:]
		if s[0] == '\r' {
			if body_pattern_prefix_equal(s, true, boundary) {
				return k
			}
		} else if s[0] == '\n' {
			if body_pattern_prefix_equal(s, false, boundary) {
				return k
			}
		}
	}
	return 0
}

// parser_init resets p to parse the given boundary with limits and allocator.
@(require_results)
parser_init :: proc(p: ^Parser, boundary: string, limits := Limits{}, allocator := context.allocator) -> Error {
	if p == nil {
		return .Invalid_Boundary
	}
	parser_destroy(p)
	if verr := validate_boundary(boundary); verr != .None {
		return verr
	}
	alloc := default_allocator(allocator)
	p.allocator = alloc
	p.limits = resolve_limits(limits)
	p.boundary.allocator = alloc
	p.carry.allocator = alloc
	p.hdr_buf.allocator = alloc
	p.headers.allocator = alloc
	p.meta_buf.allocator = alloc
	if _, aerr := append(&p.boundary, ..transmute([]u8)boundary); aerr != nil {
		parser_destroy(p)
		return .Out_Of_Memory
	}
	p.state = .Preamble
	p.pream_line_start = true
	return .None
}

// parser_destroy releases all parser-owned storage and zeroes p.
parser_destroy :: proc(p: ^Parser) {
	if p == nil {
		return
	}
	delete(p.boundary)
	delete(p.carry)
	delete(p.hdr_buf)
	delete(p.headers)
	delete(p.meta_buf)
	p^ = {}
}

// parser_reset reuses p's allocator, limits and capacities with a new boundary.
@(require_results)
parser_reset :: proc(p: ^Parser, boundary: string) -> Error {
	if p == nil {
		return .Invalid_Boundary
	}
	if verr := validate_boundary(boundary); verr != .None {
		return verr
	}
	if p.state == .Uninit {
		return parser_init(p, boundary)
	}
	clear(&p.boundary)
	if _, aerr := append(&p.boundary, ..transmute([]u8)boundary); aerr != nil {
		return .Out_Of_Memory
	}
	clear(&p.carry)
	clear(&p.hdr_buf)
	clear(&p.headers)
	clear(&p.meta_buf)
	p.state = .Preamble
	p.failed = .None
	p.in_part = false
	p.hdr_line_len = 0
	p.hdr_cr = false
	p.headers_need_reset = false
	p.meta = {}
	p.part_count = 0
	p.part_bytes = 0
	p.pream_line_start = true
	return .None
}

@(private)
step_preamble :: proc(p: ^Parser, ctx: ^Step_Ctx) -> Step_Status {
	input := ctx.input
	n := len(input)
	pos := ctx.pos
	boundary := p.boundary[:]
	if len(p.carry) > 0 {
		carry := p.carry[:]
		need := 2 + len(boundary) - len(carry)
		avail := n - pos
		if avail > need {
			avail = need
		}
		j := 0
		for j < avail {
			if input[pos + j] != preamble_marker_byte(boundary, len(carry) + j) {
				break
			}
			j += 1
		}
		if j < avail {
			clear(&p.carry)
			p.pream_line_start = false
		} else if avail == need {
			pos += avail
			clear(&p.carry)
			p.state = .Boundary_Padding
			ctx.pos = pos
			return .Continue
		} else {
			if _, aerr := append(&p.carry, ..input[pos:n]); aerr != nil {
				parser_fail(p, .Out_Of_Memory)
				return .Fail
			}
			ctx.pos = n
			return .Need_More
		}
	}
	i := find_byte(input, pos, '-')
	for i < n {
		line_start := i == 0 ? p.pream_line_start : input[i - 1] == '\n'
		if line_start {
			matched, st := match_preamble_marker(input, i, boundary)
			switch st {
			case .Full:
				ctx.pos = i + matched
				p.state = .Boundary_Padding
				p.pream_line_start = false
				return .Continue
			case .Partial:
				clear(&p.carry)
				if _, aerr := append(&p.carry, ..input[i:n]); aerr != nil {
					parser_fail(p, .Out_Of_Memory)
					return .Fail
				}
				p.pream_line_start = true
				ctx.pos = n
				return .Need_More
			case .No:
				i += 1
			}
		} else {
			i += 1
		}
		i = find_byte(input, i, '-')
	}
	if n > 0 {
		p.pream_line_start = input[n - 1] == '\n'
	}
	ctx.pos = n
	return .Need_More
}

@(private)
boundary_line_done :: proc(p: ^Parser, ctx: ^Step_Ctx) -> Step_Status {
	p.state = .Headers
	p.headers_need_reset = true
	p.pream_line_start = false
	if p.in_part {
		p.in_part = false
		ctx.ev = Event{kind = .Part_End}
		return .Emit
	}
	return .Continue
}

@(private)
step_boundary :: proc(p: ^Parser, ctx: ^Step_Ctx) -> Step_Status {
	input := ctx.input
	n := len(input)
	pos := ctx.pos
	for {
		switch p.state {
		case .Boundary_Padding:
			for pos < n {
				b := input[pos]
				if b == ' ' || b == '\t' {
					pos += 1
					continue
				}
				if b == '-' {
					pos += 1
					p.state = .Boundary_Close_Dash
					break
				}
				if b == '\r' {
					pos += 1
					p.state = .Boundary_CRLF
					break
				}
				if b == '\n' {
					pos += 1
					ctx.pos = pos
					return boundary_line_done(p, ctx)
				}
				parser_fail(p, .Malformed)
				ctx.pos = pos
				return .Fail
			}
			if pos >= n {
				ctx.pos = pos
				return .Need_More
			}
		case .Boundary_Close_Dash:
			if pos >= n {
				ctx.pos = pos
				return .Need_More
			}
			if input[pos] != '-' {
				parser_fail(p, .Malformed)
				ctx.pos = pos
				return .Fail
			}
			pos += 1
			p.state = .Done
			ctx.pos = pos
			if p.in_part {
				p.in_part = false
				ctx.ev = Event{kind = .Part_End}
				return .Emit
			}
			return .Continue
		case .Boundary_CRLF:
			if pos >= n {
				ctx.pos = pos
				return .Need_More
			}
			if input[pos] != '\n' {
				parser_fail(p, .Invalid_Header)
				ctx.pos = pos
				return .Fail
			}
			pos += 1
			ctx.pos = pos
			return boundary_line_done(p, ctx)
		case .Uninit, .Preamble, .Headers, .Body, .Done:
			return .Continue
		}
	}
}

@(private)
step_headers :: proc(p: ^Parser, ctx: ^Step_Ctx) -> Step_Status {
	if p.headers_need_reset {
		clear(&p.hdr_buf)
		clear(&p.headers)
		clear(&p.meta_buf)
		p.meta = {}
		p.hdr_line_len = 0
		p.hdr_cr = false
		p.headers_need_reset = false
	}
	input := ctx.input
	n := len(input)
	pos := ctx.pos
	limit := p.limits.max_header_bytes
	for pos < n {
		b := input[pos]
		if len(p.hdr_buf) >= limit {
			parser_fail(p, .Limit_Exceeded)
			ctx.pos = pos
			return .Fail
		}
		if _, aerr := append(&p.hdr_buf, b); aerr != nil {
			parser_fail(p, .Out_Of_Memory)
			ctx.pos = pos
			return .Fail
		}
		pos += 1
		if b == '\r' {
			if p.hdr_cr {
				parser_fail(p, .Invalid_Header)
				ctx.pos = pos
				return .Fail
			}
			p.hdr_cr = true
			continue
		}
		if b == '\n' {
			if p.hdr_line_len == 0 {
				term := p.hdr_cr ? 2 : 1
				hdr_end := len(p.hdr_buf) - term
				p.hdr_cr = false
				p.hdr_line_len = 0
				if p.part_count >= p.limits.max_parts {
					parser_fail(p, .Limit_Exceeded)
					ctx.pos = pos
					return .Fail
				}
				if perr := parse_header_block(
					p.hdr_buf[:hdr_end],
					&p.headers,
					&p.meta,
					&p.meta_buf,
					p.limits.max_headers_per_part,
				); perr != .None {
					parser_fail(p, perr)
					ctx.pos = pos
					return .Fail
				}
				p.part_count += 1
				p.part_bytes = 0
				clear(&p.carry)
				p.state = .Body
				p.in_part = true
				ctx.ev = Event{kind = .Part_Start, meta = p.meta}
				ctx.pos = pos
				return .Emit
			}
			p.hdr_line_len = 0
			p.hdr_cr = false
			continue
		}
		if p.hdr_cr {
			parser_fail(p, .Invalid_Header)
			ctx.pos = pos
			return .Fail
		}
		p.hdr_line_len += 1
	}
	ctx.pos = pos
	return .Need_More
}

@(private)
body_emit_data :: proc(p: ^Parser, ctx: ^Step_Ctx, data: []u8, consumed: int) -> Step_Status {
	limit := p.limits.max_part_bytes
	if limit >= 0 && p.part_bytes + i64(len(data)) > limit {
		parser_fail(p, .Limit_Exceeded)
		return .Fail
	}
	p.part_bytes += i64(len(data))
	ctx.ev = Event{kind = .Part_Data, data = data}
	ctx.pos = consumed
	return .Emit
}

@(private)
body_carry_ready :: proc(p: ^Parser, ctx: ^Step_Ctx, plen: int) -> Step_Status {
	input := ctx.input
	n := len(input)
	pos := ctx.pos
	if len(p.carry) == plen + 1 {
		if pos >= n {
			ctx.pos = pos
			return .Need_More
		}
		if input[pos] == '-' {
			clear(&p.carry)
			p.state = .Boundary_Close_Dash
			ctx.pos = pos
			return .Continue
		}
		data := p.carry[:]
		clear(&p.carry)
		return body_emit_data(p, ctx, data, pos)
	}
	if pos >= n {
		ctx.pos = pos
		return .Need_More
	}
	c := input[pos]
	if c == '-' {
		if pos + 1 >= n {
			if _, aerr := append(&p.carry, u8('-')); aerr != nil {
				parser_fail(p, .Out_Of_Memory)
				return .Fail
			}
			ctx.pos = n
			return .Need_More
		}
		if input[pos + 1] != '-' {
			data := p.carry[:]
			clear(&p.carry)
			return body_emit_data(p, ctx, data, pos)
		}
		clear(&p.carry)
		p.state = .Boundary_Padding
		ctx.pos = pos
		return .Continue
	}
	if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
		clear(&p.carry)
		p.state = .Boundary_Padding
		ctx.pos = pos
		return .Continue
	}
	data := p.carry[:]
	clear(&p.carry)
	return body_emit_data(p, ctx, data, pos)
}

@(private)
step_body_carry :: proc(p: ^Parser, ctx: ^Step_Ctx, boundary: []u8) -> (Step_Status, bool) {
	if len(p.carry) == 0 {
		return .Continue, false
	}
	input := ctx.input
	n := len(input)
	pos := ctx.pos
	carry := p.carry[:]
	crlf := carry[0] == '\r'
	plen := body_pattern_len(crlf, len(boundary))
	if len(carry) >= plen {
		return body_carry_ready(p, ctx, plen), true
	}
	need := plen - len(carry)
	avail := n - pos
	if avail > need {
		avail = need
	}
	j := 0
	for j < avail {
		if input[pos + j] != body_pattern_byte(crlf, len(carry) + j, boundary) {
			break
		}
		j += 1
	}
	if j < avail {
		data := p.carry[:]
		clear(&p.carry)
		return body_emit_data(p, ctx, data, pos), true
	}
	next := pos + avail
	if avail < need || next >= n {
		if _, aerr := append(&p.carry, ..input[pos:next]); aerr != nil {
			parser_fail(p, .Out_Of_Memory)
			return .Fail, true
		}
		ctx.pos = n
		return .Need_More, true
	}
	c := input[next]
	if c == '-' {
		if next + 1 >= n {
			if _, aerr := append(&p.carry, ..input[pos:next + 1]); aerr != nil {
				parser_fail(p, .Out_Of_Memory)
				return .Fail, true
			}
			ctx.pos = n
			return .Need_More, true
		}
		if input[next + 1] != '-' {
			data := p.carry[:]
			clear(&p.carry)
			return body_emit_data(p, ctx, data, pos), true
		}
		clear(&p.carry)
		p.state = .Boundary_Padding
		ctx.pos = next
		return .Continue, true
	}
	if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
		clear(&p.carry)
		p.state = .Boundary_Padding
		ctx.pos = next
		return .Continue, true
	}
	data := p.carry[:]
	clear(&p.carry)
	return body_emit_data(p, ctx, data, pos), true
}

@(private)
step_body :: proc(p: ^Parser, ctx: ^Step_Ctx) -> Step_Status {
	boundary := p.boundary[:]
	if status, handled := step_body_carry(p, ctx, boundary); handled {
		return status
	}
	input := ctx.input
	n := len(input)
	pos := ctx.pos
	if pos >= n {
		ctx.pos = pos
		return .Need_More
	}
	found_at, dlen, st := find_body_delimiter(input[pos:], boundary)
	switch st {
	case .Full:
		absolute := pos + found_at
		if found_at > 0 {
			return body_emit_data(p, ctx, input[pos:absolute], absolute)
		}
		ctx.pos = pos + dlen
		p.state = .Boundary_Padding
		return .Continue
	case .Partial:
		absolute := pos + found_at
		clear(&p.carry)
		if absolute > pos {
			if _, aerr := append(&p.carry, ..input[absolute:n]); aerr != nil {
				parser_fail(p, .Out_Of_Memory)
				return .Fail
			}
			return body_emit_data(p, ctx, input[pos:absolute], n)
		}
		if _, aerr := append(&p.carry, ..input[pos:n]); aerr != nil {
			parser_fail(p, .Out_Of_Memory)
			return .Fail
		}
		ctx.pos = n
		return .Need_More
	case .No:
		suffix := body_suffix_prefix_len(input[pos:], boundary)
		safe_end := n - suffix
		if safe_end > pos {
			if suffix > 0 {
				clear(&p.carry)
				if _, aerr := append(&p.carry, ..input[safe_end:n]); aerr != nil {
					parser_fail(p, .Out_Of_Memory)
					return .Fail
				}
			}
			return body_emit_data(p, ctx, input[pos:safe_end], n)
		}
		clear(&p.carry)
		if _, aerr := append(&p.carry, ..input[pos:n]); aerr != nil {
			parser_fail(p, .Out_Of_Memory)
			return .Fail
		}
		ctx.pos = n
		return .Need_More
	}
	return .Continue
}

// parser_step consumes one buffered input region and returns at most one event.
// The caller advances input = input[consumed:] and keeps calling until Need_More
// or Done. On Need_More all provided input has been consumed (consumed == len(input)).
@(require_results)
parser_step :: proc(p: ^Parser, input: []u8, eof := false) -> (ev: Event, consumed: int, err: Error) {
	if p == nil {
		return {}, 0, .Invalid_Boundary
	}
	if p.failed != .None {
		return {}, 0, p.failed
	}
	if p.state == .Uninit {
		return {}, 0, .Invalid_Boundary
	}
	if p.state == .Done {
		return Event{kind = .Done}, len(input), .None
	}
	ctx := Step_Ctx{input = input, pos = 0}
	for {
		status: Step_Status
		switch p.state {
		case .Uninit:
			return {}, ctx.pos, .Invalid_Boundary
		case .Preamble:
			status = step_preamble(p, &ctx)
		case .Boundary_Padding, .Boundary_Close_Dash, .Boundary_CRLF:
			status = step_boundary(p, &ctx)
		case .Headers:
			status = step_headers(p, &ctx)
		case .Body:
			status = step_body(p, &ctx)
		case .Done:
			return Event{kind = .Done}, len(input), .None
		}
		switch status {
		case .Continue:
			continue
		case .Need_More:
			if eof {
				perr := parser_fail(p, .Eof)
				return {}, ctx.pos, perr
			}
			return Event{kind = .Need_More}, ctx.pos, .None
		case .Emit:
			return ctx.ev, ctx.pos, .None
		case .Fail:
			return {}, ctx.pos, parser_fail(p, .Malformed)
		}
	}
}
