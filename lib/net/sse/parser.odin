package sse

// Sans-I/O incremental WHATWG HTML Living Standard section 9.2.6 event-stream
// parser. It imports no network or OS package; callers feed bytes and pull
// complete events.

import "base:intrinsics"
import "base:runtime"
import "core:simd"

@(private)
UTF8_BOM :: [3]u8{0xEF, 0xBB, 0xBF}

@(private)
MESSAGE_EVENT :: "message"

@(private)
Raw_Event :: struct {
	event_off: int,
	event_len: int,
	data_off:  int,
	data_len:  int,
	id_off:    int,
	id_len:    int,
	has_id:    bool,
	retry_ms:  i64,
	has_retry: bool,
}

// Parser is a valid zero-init incremental SSE parser. Call parser_init to
// choose explicit limits and an allocator, and parser_destroy when done.
Parser :: struct {
	allocator:       runtime.Allocator,
	max_line_bytes:  int,
	max_event_bytes: int,
	line:            [dynamic]u8,
	event_buf:       [dynamic]u8,
	data_buf:        [dynamic]u8,
	id_buffer:       [dynamic]u8,
	last_event_id:   [dynamic]u8,
	retry_ms:        i64,
	has_retry:       bool,
	event_retry_ms:  i64,
	event_has_retry: bool,
	has_id_field:    bool,
	bom_state:       int,
	bom_done:        bool,
	pending_lf:      bool,
	failed:          Error,
	finished:        bool,
	out_events:      [dynamic]Raw_Event,
	out_bytes:       [dynamic]u8,
	out_head:        int,
}

@(private)
dyn_bytes :: proc(allocator: runtime.Allocator) -> [dynamic]u8 {
	d: [dynamic]u8
	d.allocator = allocator
	return d
}

// parser_init resets p to an empty parser with the given limits and allocator.
// A zero limit field uses its DEFAULT_* value.
parser_init :: proc(p: ^Parser, limits := Limits{}, allocator := context.allocator) {
	if p == nil {
		return
	}
	parser_destroy(p)
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	p.allocator = alloc
	p.max_line_bytes = limits.max_line_bytes
	if p.max_line_bytes <= 0 {
		p.max_line_bytes = DEFAULT_MAX_LINE_BYTES
	}
	p.max_event_bytes = limits.max_event_bytes
	if p.max_event_bytes <= 0 {
		p.max_event_bytes = DEFAULT_MAX_EVENT_BYTES
	}
	p.line = dyn_bytes(alloc)
	p.event_buf = dyn_bytes(alloc)
	p.data_buf = dyn_bytes(alloc)
	p.id_buffer = dyn_bytes(alloc)
	p.last_event_id = dyn_bytes(alloc)
	p.out_events = make([dynamic]Raw_Event, alloc)
	p.out_bytes = dyn_bytes(alloc)
}

// parser_destroy releases all parser-owned storage and leaves p zeroed.
parser_destroy :: proc(p: ^Parser) {
	if p == nil {
		return
	}
	delete(p.line)
	delete(p.event_buf)
	delete(p.data_buf)
	delete(p.id_buffer)
	delete(p.last_event_id)
	delete(p.out_events)
	delete(p.out_bytes)
	p^ = {}
}

// parser_reset resets parsing state and persistent fields back to the initial
// empty stream state while keeping the configured allocator, limits and buffer
// capacities.
parser_reset :: proc(p: ^Parser) {
	if p == nil {
		return
	}
	clear(&p.line)
	clear(&p.event_buf)
	clear(&p.data_buf)
	clear(&p.id_buffer)
	clear(&p.last_event_id)
	clear(&p.out_events)
	clear(&p.out_bytes)
	p.retry_ms = 0
	p.has_retry = false
	p.event_retry_ms = 0
	p.event_has_retry = false
	p.has_id_field = false
	p.bom_state = 0
	p.bom_done = false
	p.pending_lf = false
	p.failed = .None
	p.finished = false
	p.out_head = 0
}

@(private)
line_limit :: proc(p: ^Parser) -> int {
	if p.max_line_bytes <= 0 {
		return DEFAULT_MAX_LINE_BYTES
	}
	return p.max_line_bytes
}

@(private)
event_limit :: proc(p: ^Parser) -> int {
	if p.max_event_bytes <= 0 {
		return DEFAULT_MAX_EVENT_BYTES
	}
	return p.max_event_bytes
}

@(private)
parser_fail :: proc(p: ^Parser, err: Error) -> Error {
	if p.failed == .None {
		p.failed = err
	}
	return p.failed
}

@(private)
parser_clear_drained :: proc(p: ^Parser) {
	if p.out_head > 0 && p.out_head >= len(p.out_events) {
		clear(&p.out_events)
		clear(&p.out_bytes)
		p.out_head = 0
	}
}

@(private)
parser_append_bytes :: proc(p: ^Parser, dst: ^[dynamic]u8, data: []u8) -> Error {
	if len(data) == 0 {
		return .None
	}
	if _, aerr := append(dst, ..data); aerr != nil {
		return parser_fail(p, .Out_Of_Memory)
	}
	return .None
}

@(private)
parser_append_byte :: proc(p: ^Parser, dst: ^[dynamic]u8, b: u8) -> Error {
	if _, aerr := append(dst, b); aerr != nil {
		return parser_fail(p, .Out_Of_Memory)
	}
	return .None
}

@(private)
parser_set_bytes :: proc(p: ^Parser, dst: ^[dynamic]u8, data: []u8) -> Error {
	clear(dst)
	return parser_append_bytes(p, dst, data)
}

@(private)
parse_retry_digits :: proc(value: []u8) -> (i64, bool) {
	if len(value) == 0 {
		return 0, false
	}
	result: i64 = 0
	for b in value {
		if b < '0' || b > '9' {
			return 0, false
		}
		digit := i64(b - '0')
		if result > (max(i64) - digit) / 10 {
			return 0, false
		}
		result = result * 10 + digit
	}
	return result, true
}

@(private)
has_nul_byte :: proc(data: []u8) -> bool {
	for b in data {
		if b == 0 {
			return true
		}
	}
	return false
}

@(private)
parser_dispatch :: proc(p: ^Parser) -> Error {
	// Spec dispatch step 1: commit the last event ID buffer even when the
	// block carries no data line. Without a new id field the id buffer still
	// equals last_event_id from the prior commit, so the copy is skipped.
	if p.has_id_field {
		if err := parser_set_bytes(p, &p.last_event_id, p.id_buffer[:]); err != .None {
			return err
		}
	}
	if len(p.data_buf) == 0 {
		clear(&p.event_buf)
		p.has_id_field = false
		p.event_has_retry = false
		p.event_retry_ms = 0
		return .None
	}
	event_bytes: []u8
	if len(p.event_buf) > 0 {
		event_bytes = p.event_buf[:]
	} else {
		event_bytes = transmute([]u8)string(MESSAGE_EVENT)
	}
	data_len := len(p.data_buf) - 1
	event_off := len(p.out_bytes)
	if err := parser_append_bytes(p, &p.out_bytes, event_bytes); err != .None {
		return err
	}
	data_off := len(p.out_bytes)
	if err := parser_append_bytes(p, &p.out_bytes, p.data_buf[:data_len]); err != .None {
		return err
	}
	id_off := len(p.out_bytes)
	id_len := 0
	if p.has_id_field {
		id_len = len(p.id_buffer)
		if err := parser_append_bytes(p, &p.out_bytes, p.id_buffer[:]); err != .None {
			return err
		}
	}
	raw := Raw_Event{
		event_off = event_off,
		event_len = len(event_bytes),
		data_off  = data_off,
		data_len  = data_len,
		id_off    = id_off,
		id_len    = id_len,
		has_id    = p.has_id_field,
		retry_ms  = p.event_retry_ms,
		has_retry = p.event_has_retry,
	}
	if _, aerr := append(&p.out_events, raw); aerr != nil {
		return parser_fail(p, .Out_Of_Memory)
	}
	clear(&p.event_buf)
	clear(&p.data_buf)
	p.has_id_field = false
	p.event_has_retry = false
	p.event_retry_ms = 0
	return .None
}

@(private)
parser_append_data :: proc(p: ^Parser, value: []u8) -> Error {
	limit := event_limit(p)
	if len(p.data_buf) > limit {
		return parser_fail(p, .Event_Too_Large)
	}
	remaining := limit - len(p.data_buf)
	if len(value) >= remaining {
		return parser_fail(p, .Event_Too_Large)
	}
	if err := parser_append_bytes(p, &p.data_buf, value); err != .None {
		return err
	}
	return parser_append_byte(p, &p.data_buf, u8('\n'))
}

@(private)
parser_process_field :: proc(p: ^Parser, field, value: []u8) -> Error {
	field_name := string(field)
	if field_name == "event" {
		return parser_set_bytes(p, &p.event_buf, value)
	}
	if field_name == "data" {
		return parser_append_data(p, value)
	}
	if field_name == "id" {
		if has_nul_byte(value) {
			return .None
		}
		if err := parser_set_bytes(p, &p.id_buffer, value); err != .None {
			return err
		}
		p.has_id_field = true
		return .None
	}
	if field_name == "retry" {
		if retry, ok := parse_retry_digits(value); ok {
			p.retry_ms = retry
			p.has_retry = true
			p.event_retry_ms = retry
			p.event_has_retry = true
		}
	}
	return .None
}

@(private)
parser_process_line_bytes :: proc(p: ^Parser, line: []u8) -> Error {
	if len(line) == 0 {
		return parser_dispatch(p)
	}
	if line[0] == ':' {
		return .None
	}
	colon := -1
	for i in 0 ..< len(line) {
		if line[i] == ':' {
			colon = i
			break
		}
	}
	if colon < 0 {
		return parser_process_field(p, line, nil)
	}
	value := line[colon + 1:]
	if len(value) > 0 && value[0] == ' ' {
		value = value[1:]
	}
	return parser_process_field(p, line[:colon], value)
}

@(private)
parser_process_line :: proc(p: ^Parser) -> Error {
	return parser_process_line_bytes(p, p.line[:])
}

@(private)
parser_process_byte :: proc(p: ^Parser, b: u8) -> Error {
	if p.pending_lf {
		p.pending_lf = false
		if b == '\n' {
			return .None
		}
	}
	if b == '\n' || b == '\r' {
		p.pending_lf = b == '\r'
		err := parser_process_line(p)
		clear(&p.line)
		return err
	}
	if len(p.line) >= line_limit(p) {
		return parser_fail(p, .Line_Too_Long)
	}
	if _, aerr := append(&p.line, b); aerr != nil {
		return parser_fail(p, .Out_Of_Memory)
	}
	return .None
}

@(private)
parser_feed_bom :: proc(p: ^Parser, b: u8) -> (consumed: bool, err: Error) {
	if p.bom_done {
		return false, .None
	}
	bom := UTF8_BOM
	if b == bom[p.bom_state] {
		p.bom_state += 1
		if p.bom_state == len(bom) {
			p.bom_state = 0
			p.bom_done = true
		}
		return true, .None
	}
	for i in 0 ..< p.bom_state {
		if perr := parser_process_byte(p, bom[i]); perr != .None {
			return false, perr
		}
	}
	p.bom_state = 0
	p.bom_done = true
	return false, .None
}

// scan_line_end returns the index of the first CR or LF at or after start.
// Bounds: main loops require i <= n-16; the tail load starts at n-16 (valid
// for n >= 16) and lanes before i are masked off. Input is immutable during
// the scan and loads are unaligned.
@(private)
scan_line_end :: proc "contextless" (buf: []u8, start: int) -> int #no_bounds_check {
	n := len(buf)
	i := start
	when simd.HAS_HARDWARE_SIMD {
		base_ptr := uintptr(raw_data(buf))
		V :: simd.u8x16
		for i <= n - 16 {
			v := intrinsics.unaligned_load((^V)(base_ptr + uintptr(i)))
			mask := simd.lanes_eq(v, V('\r')) | simd.lanes_eq(v, V('\n'))
			bits := transmute(u16)intrinsics.simd_extract_msbs(mask)
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(u16(bits)))
			}
			i += 16
		}
		if i < n && n >= 16 {
			base := n - 16
			v := intrinsics.unaligned_load((^V)(base_ptr + uintptr(base)))
			mask := simd.lanes_eq(v, V('\r')) | simd.lanes_eq(v, V('\n'))
			xbits := u32(transmute(u16)intrinsics.simd_extract_msbs(mask))
			xbits &= u32(0xFFFF) << uint(i - base)
			bits := u16(xbits)
			if bits != 0 {
				return base + int(intrinsics.count_trailing_zeros(bits))
			}
			return n
		}
	}
	for i < n {
		c := buf[i]
		if c == '\r' || c == '\n' {
			return i
		}
		i += 1
	}
	return n
}

@(private)
parser_append_limited :: proc(p: ^Parser, data: []u8) -> Error {
	if _, aerr := append(&p.line, ..data); aerr != nil {
		return parser_fail(p, .Out_Of_Memory)
	}
	return .None
}

@(private)
parser_feed_plain :: proc(p: ^Parser, chunk: []u8) -> Error {
	limit := line_limit(p)
	i := 0
	n := len(chunk)
	for i < n {
		if p.pending_lf {
			p.pending_lf = false
			if chunk[i] == '\n' {
				i += 1
				continue
			}
		}
		remaining := limit - len(p.line)
		if remaining < 0 {
			return parser_fail(p, .Line_Too_Long)
		}
		chunk_remaining := n - i
		search_end := n
		if remaining < chunk_remaining {
			search_end = i + remaining + 1
		}
		stop := scan_line_end(chunk[:search_end], i)
		run := stop - i
		if run > limit - len(p.line) {
			take := limit - len(p.line)
			if take > 0 {
				if err := parser_append_limited(p, chunk[i:i + take]); err != .None {
					return err
				}
			}
			return parser_fail(p, .Line_Too_Long)
		}
		if stop >= n {
			if run > 0 {
				if err := parser_append_limited(p, chunk[i:stop]); err != .None {
					return err
				}
			}
			break
		}
		line: []u8
		if len(p.line) == 0 {
			line = chunk[i:stop]
		} else {
			if run > 0 {
				if err := parser_append_limited(p, chunk[i:stop]); err != .None {
					return err
				}
			}
			line = p.line[:]
		}
		p.pending_lf = chunk[stop] == '\r'
		err := parser_process_line_bytes(p, line)
		clear(&p.line)
		if err != .None {
			return err
		}
		i = stop + 1
	}
	return .None
}

// parser_feed consumes one chunk of stream bytes. It may queue zero or more
// complete events for parser_next. Errors are fatal for this parser instance;
// events queued before the error are still returned by parser_next first.
@(require_results)
parser_feed :: proc(p: ^Parser, chunk: []u8) -> Error {
	if p == nil {
		return .Invalid_Argument
	}
	if p.failed != .None {
		return p.failed
	}
	if p.finished {
		return .Closed
	}
	parser_clear_drained(p)
	i := 0
	n := len(chunk)
	for i < n && !p.bom_done {
		consumed, berr := parser_feed_bom(p, chunk[i])
		if berr != .None {
			return berr
		}
		if consumed {
			i += 1
			continue
		}
		// The BOM prefix bytes were replayed; process the mismatching byte
		// with the fast path below.
		break
	}
	if i < n {
		return parser_feed_plain(p, chunk[i:])
	}
	return .None
}

// parser_next yields the next complete event. out borrows parser buffers that
// stay valid until the next parser_next, parser_feed, parser_reset or
// parser_destroy call. With no event it returns (false, .None), or the stored
// fatal error, or .Eof once parser_finish has run and all events are drained.
@(require_results)
parser_next :: proc(p: ^Parser, out: ^Event) -> (ok: bool, err: Error) {
	if p == nil || out == nil {
		return false, .Invalid_Argument
	}
	out^ = {}
	parser_clear_drained(p)
	if p.out_head < len(p.out_events) {
		raw := p.out_events[p.out_head]
		p.out_head += 1
		bytes := p.out_bytes[:]
		out^ = Event{
			event     = string(bytes[raw.event_off:raw.event_off + raw.event_len]),
			data      = string(bytes[raw.data_off:raw.data_off + raw.data_len]),
			id        = string(bytes[raw.id_off:raw.id_off + raw.id_len]),
			has_id    = raw.has_id,
			retry_ms  = raw.retry_ms,
			has_retry = raw.has_retry,
		}
		return true, .None
	}
	if p.failed != .None {
		return false, p.failed
	}
	if p.finished {
		return false, .Eof
	}
	return false, .None
}

// parser_finish marks end of input. Per WHATWG, incomplete pending line and
// event data are discarded; already queued events remain available to
// parser_next, which then reports .Eof.
@(require_results)
parser_finish :: proc(p: ^Parser) -> Error {
	if p == nil {
		return .Invalid_Argument
	}
	if p.failed != .None {
		p.finished = true
		return p.failed
	}
	clear(&p.line)
	clear(&p.event_buf)
	clear(&p.data_buf)
	p.has_id_field = false
	p.event_has_retry = false
	p.event_retry_ms = 0
	p.pending_lf = false
	p.finished = true
	return .None
}

// parser_last_event_id returns the committed last event ID string. The view is
// owned by p and invalidated by feed/reset/destroy or the next id commit.
parser_last_event_id :: proc(p: ^Parser) -> string {
	if p == nil {
		return ""
	}
	return string(p.last_event_id[:])
}

// parser_retry_ms returns the most recent valid reconnection time and whether
// a retry field has been seen.
parser_retry_ms :: proc(p: ^Parser) -> (i64, bool) {
	if p == nil {
		return 0, false
	}
	return p.retry_ms, p.has_retry
}

// parser_seed_last_event_id sets both the committed last event ID and the
// stream id buffer, used by the client driver for reconnect Last-Event-ID.
@(private)
parser_seed_last_event_id :: proc(p: ^Parser, id: string) -> Error {
	if p == nil {
		return .Invalid_Argument
	}
	data := transmute([]u8)id
	if err := parser_set_bytes(p, &p.id_buffer, data); err != .None {
		return err
	}
	return parser_set_bytes(p, &p.last_event_id, data)
}
