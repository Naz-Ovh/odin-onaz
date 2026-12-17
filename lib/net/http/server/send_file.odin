package server

import "core:os"
import "core:time"
import "onaz:net/http/parse"
import "onaz:net/loop"

Send_File_Options :: struct {
	content_type:        string,
	max_chunk_bytes:     int,
	enable_range:        bool,
	enable_etag:         bool,
	cache_control:       string,
	content_disposition: string,
}

DEFAULT_SEND_FILE_OPTIONS :: Send_File_Options{
	max_chunk_bytes = 1024 * 1024,
	enable_range    = true,
	enable_etag     = true,
}

// File_Stream is the active zero-copy response body state kept on Resp_State.
File_Stream :: struct {
	file:      ^os.File,
	offset:    i64,
	remaining: i64,
	max_chunk: int,
	corked:    bool,
}

@(private)
release_file_stream :: proc (fs: ^File_Stream) {
	if fs.file != nil {
		_ = os.close(fs.file)
	}
	fs^ = {}
}

@(private)
cleanup_send_file_stream :: proc (c: ^Conn_State) {
	x := c.extra
	if x == nil {
		return
	}
	fs := &x.resp.send_file
	if fs.file == nil && !fs.corked {
		return
	}
	if fs.corked {
		_ = loop.set_tcp_cork(&c.server.lp, c.sock, false)
		fs.corked = false
	}
	release_file_stream(fs)
}


@(private)
add_file_headers :: proc (h: Response_Handle, content_type, etag, content_range: string,
                          length: i64, opts: Send_File_Options) -> bool {
	if len(content_type) > 0 && !response_header(h, "Content-Type", content_type) {
		return false
	}
	cl_buf: [24]u8
	pos := 0
	if length < 0 || !put_uint(cl_buf[:], &pos, u64(length), 0) {
		return false
	}
	if !response_header(h, "Content-Length", string(cl_buf[:pos])) {
		return false
	}
	if !response_header(h, "Accept-Ranges", "bytes") {
		return false
	}
	if len(etag) > 0 && !response_header(h, "ETag", etag) {
		return false
	}
	if len(content_range) > 0 && !response_header(h, "Content-Range", content_range) {
		return false
	}
	if len(opts.cache_control) > 0 && !response_header(h, "Cache-Control", opts.cache_control) {
		return false
	}
	if len(opts.content_disposition) > 0 &&
	   !response_header(h, "Content-Disposition", opts.content_disposition) {
		return false
	}
	return true
}

@(private)
finish_simple_file_response :: proc (h: Response_Handle, c: ^Conn_State) -> Response_Error {
	if response_end(h) {
		return .None
	}
	if c.closed {
		return .Closed
	}
	return .Invalid
}

@(private)
pump_send_file :: proc (c: ^Conn_State) -> (ok: bool, done: bool) {
	x := c.extra
	if x == nil {
		return false, false
	}
	r := &x.resp
	fs := &r.send_file
	if fs.file == nil {
		return true, true
	}
	max_chunk := fs.max_chunk
	if max_chunk <= 0 {
		max_chunk = DEFAULT_SEND_FILE_OPTIONS.max_chunk_bytes
	}
	for fs.remaining > 0 {
		if len(r.pending) > 0 {
			ferr := out_flush(c)
			if c.closed {
				cleanup_send_file_stream(c)
				return false, false
			}
			if ferr == .Backpressure || len(r.pending) > 0 {
				return true, false
			}
			if ferr != .None {
				cleanup_send_file_stream(c)
				return false, false
			}
		}
		take := fs.remaining
		if take > i64(max_chunk) {
			take = i64(max_chunk)
		}
		n, serr := loop.sendfile(&c.server.lp, c.sock, fs.file, &fs.offset, int(take))
		if n > 0 {
			if i64(n) > fs.remaining {
				n = int(fs.remaining)
			}
			fs.remaining -= i64(n)
		}
		if serr == .Backpressure {
			return true, false
		}
		if serr != .None {
			cleanup_send_file_stream(c)
			return false, false
		}
		if n <= 0 {
			cleanup_send_file_stream(c)
			return false, false
		}
	}
	if fs.corked {
		if loop.set_tcp_cork(&c.server.lp, c.sock, false) == .None {
			fs.corked = false
		}
	}
	release_file_stream(fs)
	r.body_written = r.declared_length
	return true, true
}

@(private)
resume_send_file :: proc (c: ^Conn_State) -> (ok: bool, done: bool) {
	x := c.extra
	if x == nil {
		return false, false
	}
	r := &x.resp
	if r.send_file.file == nil {
		return true, true
	}
	ok, done = pump_send_file(c)
	if !ok {
		return false, false
	}
	if !done {
		return true, false
	}
	if !complete_wire(c) {
		return false, false
	}
	response_after_end(c)
	return true, true
}

@(private)
start_file_stream :: proc (h: Response_Handle, c: ^Conn_State, file: ^os.File,
                            start, length: i64, max_chunk: int, owned: ^bool) -> Response_Error {
	x := c.extra
	if x == nil {
		return .Closed
	}
	chunk := max_chunk
	if chunk <= 0 {
		chunk = DEFAULT_SEND_FILE_OPTIONS.max_chunk_bytes
	}
	r := &x.resp
	r.send_file = File_Stream{
		file      = file,
		offset    = start,
		remaining = length,
		max_chunk = chunk,
	}
	owned^ = false
	if loop.set_tcp_cork(&c.server.lp, c.sock, true) == .None {
		r.send_file.corked = true
	}
	if herr := flush_head(c); herr != .None {
		cleanup_send_file_stream(c)
		if !c.closed {
			loop.close(&c.server.lp, c.sock)
		}
		return herr
	}
	ok, done := pump_send_file(c)
	if !ok {
		if !c.closed {
			loop.close(&c.server.lp, c.sock)
		}
		return .Closed
	}
	if !done {
		return .None
	}
	if !complete_wire(c) {
		if !c.closed {
			loop.close(&c.server.lp, c.sock)
		}
		return .Closed
	}
	response_after_end(c)
	return .None
}

// response_send_file streams a regular file with kernel zero-copy sendfile,
// conditional ETag/304, byte ranges (206/416), HEAD and keep-alive resume.
@(require_results)
response_send_file :: proc (h: Response_Handle, path: string, req_headers: []parse.Header = nil,
                            opts := DEFAULT_SEND_FILE_OPTIONS) -> Response_Error {
	srv, c, x, ok := validate_handle(h)
	if !ok || x.resp.head_sent || len(path) == 0 {
		return .Invalid
	}
	file, oerr := os.open(path)
	if oerr != nil || file == nil {
		return .Invalid
	}
	owned := true
	defer if owned {
		_ = os.close(file)
	}
	fi, ferr := os.fstat(file, srv.allocator)
	if ferr != nil {
		return .Invalid
	}
	defer os.file_info_delete(fi, srv.allocator)
	if fi.type != .Regular || fi.size < 0 {
		return .Invalid
	}
	total := fi.size
	etag_buf: [64]u8
	etag := ""
	if opts.enable_etag {
		e, eok := format_etag(etag_buf[:], total, time.time_to_unix_nano(fi.modification_time))
		if !eok {
			return .Invalid
		}
		etag = e
		if v, has := parse.header_get(req_headers, "If-None-Match"); has && etag_list_match(v, etag) {
			if !response_status(h, 304) {
				return .Invalid
			}
			if !response_header(h, "ETag", etag) {
				return .Invalid
			}
			if len(opts.cache_control) > 0 && !response_header(h, "Cache-Control", opts.cache_control) {
				return .Invalid
			}
			return finish_simple_file_response(h, c)
		}
	}
	content_type := opts.content_type
	if len(content_type) == 0 {
		content_type = mime_type_for_path(path)
	}
	start: i64 = 0
	length := total
	status := 200
	range_buf: [96]u8
	content_range := ""
	if opts.enable_range {
		if rv, has := parse.header_get(req_headers, "Range"); has && if_range_allows(req_headers, etag) {
			rs, re: i64
			switch parse_byte_range(rv, total, &rs, &re) {
			case .None:
			case .Partial:
				status = 206
				start = rs
				length = re - rs + 1
				cr, cok := format_content_range(range_buf[:], rs, re, total, false)
				if !cok {
					return .Invalid
				}
				content_range = cr
			case .Unsatisfiable:
				if !response_status(h, 416, "Range Not Satisfiable") {
					return .Invalid
				}
				cr, cok := format_content_range(range_buf[:], 0, 0, total, true)
				if !cok || !response_header(h, "Content-Range", cr) ||
				   !response_header(h, "Accept-Ranges", "bytes") {
					return .Invalid
				}
				if len(etag) > 0 && !response_header(h, "ETag", etag) {
					return .Invalid
				}
				return finish_simple_file_response(h, c)
			}
		}
	}
	if !response_status(h, status) {
		return .Invalid
	}
	if !add_file_headers(h, content_type, etag, content_range, length, opts) {
		return .Invalid
	}
	if x.resp.is_head || length == 0 {
		return finish_simple_file_response(h, c)
	}
	return start_file_stream(h, c, file, start, length, opts.max_chunk_bytes, &owned)
}
