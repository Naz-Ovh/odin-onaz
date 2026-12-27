package ono

import "core:mem"

// The built-in access log: one fixed line buffer per loop, one writer, and an output callback
// that receives complete lines. Text lines are logfmt-style key=value pairs; JSON lines are one
// valid JSON object per line.

Log_Format :: enum u8 {
	Text,
	Json,
}

Log_Field :: enum u8 {
	Time,
	Method,
	Path,
	Query,
	Status,
	Bytes,
	Duration,
	Address,
	User_Agent,
	Referer,
	Request_Id,
	Route,
}

Log_Fields :: bit_set[Log_Field; u16]

@(private)
Log_Record :: struct {
	time_unix_ns: i64,
	duration_ns:  i64,
	body_bytes:   i64,
	status:       u16,
	method:       string,
	path:         string,
	query:        string,
	address:      string,
	user_agent:   string,
	referer:      string,
	request_id:   string,
	route:        string,
}

@(private)
Log_Buffer :: struct {
	buf:         []u8,
	len:         int,
	format:      Log_Format,
	fields:      Log_Fields,
	output:      proc(lines: []u8),
	allocator:   mem.Allocator,
	time_sec:    i64,
	time_text:   [LOG_TIME_LEN]u8,
	has_time:    bool,
}

@(private)
log_flush_lines :: proc(b: ^Log_Buffer) {
	if b.len == 0 {
		return
	}
	if b.output != nil {
		b.output(b.buf[:b.len])
	}
	b.len = 0
}

// log_buffer_init allocates the fixed line buffer. It returns false for a nil output, an unknown
// format, a size too small for one line, or an allocation failure.
@(private)
log_buffer_init :: proc(
	b: ^Log_Buffer,
	size: int,
	format: Log_Format,
	fields: Log_Fields,
	output: proc(lines: []u8),
	allocator := context.allocator,
) -> bool {
	if b == nil {
		return false
	}
	b^ = {}
	if output == nil {
		return false
	}
	if format != .Text && format != .Json {
		return false
	}
	min_size := 3 if format == .Json else 1
	if size < min_size {
		return false
	}
	buf, err := make([]u8, size, allocator)
	if err != nil {
		return false
	}
	b^ = Log_Buffer{
		buf = buf,
		format = format,
		fields = fields,
		output = output,
		allocator = allocator,
	}
	return true
}

// log_line_commit puts the newline after a finished line and flushes a full buffer at once.
@(private)
log_line_commit :: proc(b: ^Log_Buffer, start, content_len: int) {
	b.len = start + content_len
	b.buf[b.len] = '\n'
	b.len += 1
	if b.len >= len(b.buf) {
		log_flush_lines(b)
	}
}

// log_buffer_add writes one record as one complete line. A full buffer goes to output first.
@(private)
log_buffer_add :: proc(b: ^Log_Buffer, r: ^Log_Record) {
	if b == nil || r == nil || b.buf == nil || b.output == nil {
		return
	}
	start := b.len
	out := Log_Out{
		buf = b.buf[start:],
		limit = len(b.buf) - 1 - start,
	}
	ok: bool
	switch b.format {
	case .Text:
		ok = log_write_line_fast_text(&out, b, r)
	case .Json:
		log_out_put_byte(&out, '{')
		ok = log_write_line_fast_json(&out, b, r)
	}
	if !ok {
		if start > 0 {
			log_flush_lines(b)
		}
		log_write_line_cut(b, r, 0)
		if b.len >= len(b.buf) {
			log_flush_lines(b)
		}
		return
	}
	log_line_commit(b, start, out.len)
}

// log_buffer_flush sends every complete line currently held to the output callback.
@(private)
log_buffer_flush :: proc(b: ^Log_Buffer) {
	if b == nil {
		return
	}
	log_flush_lines(b)
}

// log_buffer_destroy flushes the buffer and frees its allocation.
@(private)
log_buffer_destroy :: proc(b: ^Log_Buffer) {
	if b == nil {
		return
	}
	log_flush_lines(b)
	if b.buf != nil {
		alloc := b.allocator
		if alloc.procedure == nil {
			alloc = context.allocator
		}
		delete(b.buf, alloc)
	}
	b^ = {}
}
