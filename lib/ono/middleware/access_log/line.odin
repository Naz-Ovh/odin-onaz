package access_log

import "core:mem"

// The built-in access log: one fixed line buffer per loop, one writer, and an output callback
// that receives complete lines. Text lines are logfmt-style key=value pairs; JSON lines are one
// valid JSON object per line.

// Format chooses the access log line form: Text key=value lines, or Json objects.
Format :: enum u8 {
	Text,
	Json,
}

// Field is one fact a log line may carry, named in Config.fields.
Field :: enum u8 {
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

// Fields is the set of Field values a log line carries. Empty means DEFAULT_FIELDS.
Fields :: bit_set[Field; u16]

// Internal: the facts of one logged request, ready to format.
Record :: struct {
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

// Internal: one loop's fixed log line buffer, written through output when full or at a sweep.
Buffer :: struct {
	buf:         []u8,
	len:         int,
	format:      Format,
	fields:      Fields,
	output:      proc(lines: []u8),
	allocator:   mem.Allocator,
	time_sec:    i64,
	time_text:   [LOG_TIME_LEN]u8,
	has_time:    bool,
}

@(private)
flush_lines :: proc(b: ^Buffer) {
	if b.len == 0 {
		return
	}
	if b.output != nil {
		b.output(b.buf[:b.len])
	}
	b.len = 0
}

// buffer_init allocates the fixed line buffer. It returns false for a nil output, an unknown
// format, a size too small for one line, or an allocation failure.
buffer_init :: proc(
	b: ^Buffer,
	size: int,
	format: Format,
	fields: Fields,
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
	b^ = Buffer{
		buf = buf,
		format = format,
		fields = fields,
		output = output,
		allocator = allocator,
	}
	return true
}

// line_commit puts the newline after a finished line and flushes a full buffer at once.
@(private)
line_commit :: proc(b: ^Buffer, start, content_len: int) {
	b.len = start + content_len
	b.buf[b.len] = '\n'
	b.len += 1
	if b.len >= len(b.buf) {
		flush_lines(b)
	}
}

// buffer_add writes one record as one complete line. A full buffer goes to output first.
buffer_add :: proc(b: ^Buffer, r: ^Record) {
	if b == nil || r == nil || b.buf == nil || b.output == nil {
		return
	}
	start := b.len
	out := Out{
		buf = b.buf[start:],
		limit = len(b.buf) - 1 - start,
	}
	ok: bool
	switch b.format {
	case .Text:
		ok = write_line_fast_text(&out, b, r)
	case .Json:
		out_put_byte(&out, '{')
		ok = write_line_fast_json(&out, b, r)
	}
	if !ok {
		if start > 0 {
			flush_lines(b)
		}
		write_line_cut(b, r, 0)
		if b.len >= len(b.buf) {
			flush_lines(b)
		}
		return
	}
	line_commit(b, start, out.len)
}

// buffer_flush sends every complete line currently held to the output callback.
buffer_flush :: proc(b: ^Buffer) {
	if b == nil {
		return
	}
	flush_lines(b)
}

// buffer_destroy flushes the buffer and frees its allocation.
buffer_destroy :: proc(b: ^Buffer) {
	if b == nil {
		return
	}
	flush_lines(b)
	if b.buf != nil {
		alloc := b.allocator
		if alloc.procedure == nil {
			alloc = context.allocator
		}
		delete(b.buf, alloc)
	}
	b^ = {}
}
