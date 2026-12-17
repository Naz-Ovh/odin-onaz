package mcp

// Sans-I/O newline-delimited stdio framing for JSON-RPC messages.

import "base:runtime"

// DEFAULT_MAX_LINE_BYTES caps one unterminated stdio line when
// Stdio_Framer.max_line_bytes is zero.
DEFAULT_MAX_LINE_BYTES :: 4 * 1024 * 1024

// Stdio_Framer is a valid zero-init incremental line splitter. It splits
// strictly on '\n'; '\r' is ordinary line data. Returned lines borrow the
// internal buffer until the next framer_feed, framer_destroy or reset.
Stdio_Framer :: struct {
	buf:            [dynamic]u8,
	start:          int,
	scan:           int,
	max_line_bytes: int,
	allocator:      runtime.Allocator,
}

@(private)
framer_ensure :: proc(f: ^Stdio_Framer) {
	if f.allocator.procedure == nil {
		f.allocator = context.allocator
	}
	if f.buf.allocator.procedure == nil {
		f.buf.allocator = f.allocator
	}
}

// framer_init resets f with allocator and an optional line limit.
framer_init :: proc(f: ^Stdio_Framer, allocator := context.allocator, max_line_bytes := 0) {
	if f == nil {
		return
	}
	delete(f.buf)
	f^ = {}
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	f.allocator = alloc
	f.buf.allocator = alloc
	f.max_line_bytes = max_line_bytes
}

// framer_destroy releases the framer buffer and resets f.
framer_destroy :: proc(f: ^Stdio_Framer) {
	if f == nil {
		return
	}
	delete(f.buf)
	f^ = {}
}

// framer_feed appends input bytes to the framer. Newlines are not required to
// align with feed boundaries; a line may span any number of chunks.
@(require_results)
framer_feed :: proc(f: ^Stdio_Framer, data: []u8) -> Error {
	if f == nil {
		return .Invalid_Argument
	}
	framer_ensure(f)
	if len(data) == 0 {
		return .None
	}
	if f.start >= len(f.buf) {
		clear(&f.buf)
		f.start = 0
		f.scan = 0
	}
	if _, aerr := append(&f.buf, ..data); aerr != nil {
		return .Out_Of_Memory
	}
	return .None
}

// framer_next_line returns the next complete '\n'-terminated line without its
// terminator. line borrows f's buffer until the next framer_feed call.
@(require_results)
framer_next_line :: proc(f: ^Stdio_Framer, line: ^[]u8) -> (ok: bool, err: Error) {
	if f == nil || line == nil {
		return false, .Invalid_Argument
	}
	line^ = nil
	if f.start >= len(f.buf) {
		return false, .None
	}
	scan := f.scan
	if scan < f.start {
		scan = f.start
	}
	for i in scan ..< len(f.buf) {
		if f.buf[i] == '\n' {
			line^ = f.buf[f.start:i]
			f.start = i + 1
			f.scan = f.start
			return true, .None
		}
	}
	f.scan = len(f.buf)
	limit := f.max_line_bytes
	if limit <= 0 {
		limit = DEFAULT_MAX_LINE_BYTES
	}
	if len(f.buf) - f.start > limit {
		clear(&f.buf)
		f.start = 0
		f.scan = 0
		return false, .Protocol_Error
	}
	return false, .None
}

// write_framed_line appends one JSON-RPC line plus '\n' to out. Embedded
// '\n' or '\r' bytes are rejected so a message can never inject a second line.
@(require_results)
write_framed_line :: proc(out: ^[dynamic]u8, json_line: []u8) -> Error {
	if out == nil {
		return .Invalid_Argument
	}
	for b in json_line {
		if b == '\n' || b == '\r' {
			return .Invalid_Argument
		}
	}
	start := len(out^)
	if len(json_line) > 0 {
		if _, aerr := append(out, ..json_line); aerr != nil {
			_ = resize(out, start)
			return .Out_Of_Memory
		}
	}
	if _, aerr := append(out, u8('\n')); aerr != nil {
		_ = resize(out, start)
		return .Out_Of_Memory
	}
	return .None
}
