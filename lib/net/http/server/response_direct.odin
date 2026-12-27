package server

import "base:intrinsics"

// put_u64_at writes value in decimal at out[pos:] and returns the new pos,
// or -1 when it does not fit. Bounds: pos is non-negative by the callers'
// invariant (it starts at 0 and only grows by checked returns), and every
// branch checks the digit count against len(out)-pos before writing.
@(private)
put_u64_at :: #force_inline proc "contextless" (out: []u8, pos: int, value: u64) -> int #no_bounds_check {
	if value < 10 {
		if len(out) - pos < 1 {
			return -1
		}
		out[pos] = byte('0' + value)
		return pos + 1
	}
	if value < 100 {
		if len(out) - pos < 2 {
			return -1
		}
		out[pos] = byte('0' + value / 10)
		out[pos + 1] = byte('0' + value % 10)
		return pos + 2
	}
	if value < 1000 {
		if len(out) - pos < 3 {
			return -1
		}
		out[pos] = byte('0' + value / 100)
		out[pos + 1] = byte('0' + (value / 10) % 10)
		out[pos + 2] = byte('0' + value % 10)
		return pos + 3
	}
	buf: [20]u8 = ---
	n := 0
	v := value
	for v > 0 {
		buf[n] = byte('0' + v % 10)
		n += 1
		v /= 10
	}
	if n > len(out) - pos {
		return -1
	}
	for i := 0; i < n; i += 1 {
		out[pos + i] = buf[n - 1 - i]
	}
	return pos + n
}

// store_wide copies src to dst[0:] with 8-byte load/store pairs and a byte
// tail, never a libc call. Bounds: the caller checked len(dst) >= len(src);
// every 8-byte load has i+8 <= len(src), so nothing reads past src.
@(private)
store_wide :: #force_inline proc "contextless" (dst: []u8, src: string) #no_bounds_check {
	s := transmute([]u8)src
	i := 0
	for i + 8 <= len(s) {
		w := intrinsics.unaligned_load((^u64)(uintptr(raw_data(s)) + uintptr(i)))
		intrinsics.unaligned_store((^u64)(uintptr(raw_data(dst)) + uintptr(i)), w)
		i += 8
	}
	for ; i < len(s); i += 1 {
		dst[i] = s[i]
	}
}

// copy_chunks copies src to out[pos:] and returns the new pos. Small copies
// use fixed-size stores and never call libc; large ones use one copy call.
// Bounds: the caller checked room for len(src) at pos (the reserved need in
// try_direct_answer, or a fitted stack buffer), and pos is non-negative.
@(private)
copy_chunks :: #force_inline proc "contextless" (out: []u8, pos: int, src: []u8) -> int #no_bounds_check {
	if len(src) >= 64 {
		copy(out[pos:], src)
		return pos + len(src)
	}
	p := pos
	s := src
	for len(s) >= 16 {
		sp := uintptr(raw_data(s))
		dp := uintptr(raw_data(out)) + uintptr(p)
		intrinsics.unaligned_store((^u64)(dp), intrinsics.unaligned_load((^u64)(sp)))
		intrinsics.unaligned_store((^u64)(dp + 8), intrinsics.unaligned_load((^u64)(sp + 8)))
		s = s[16:]
		p += 16
	}
	if len(s) >= 8 {
		w := intrinsics.unaligned_load((^u64)(raw_data(s)))
		intrinsics.unaligned_store((^u64)(uintptr(raw_data(out)) + uintptr(p)), w)
		s = s[8:]
		p += 8
	}
	for b in s {
		out[p] = b
		p += 1
	}
	return p
}

// copy_ready_status_line writes the ready status line of a usual code at
// out[0:]. It reports false for a code without one, writing nothing.
@(private)
copy_ready_status_line :: #force_inline proc "contextless" (out: []u8, code: int) -> bool {
	switch code {
	case 200: store_wide(out, "HTTP/1.1 200 OK\r\n")
	case 201: store_wide(out, "HTTP/1.1 201 Created\r\n")
	case 202: store_wide(out, "HTTP/1.1 202 Accepted\r\n")
	case 204: store_wide(out, "HTTP/1.1 204 No Content\r\n")
	case 206: store_wide(out, "HTTP/1.1 206 Partial Content\r\n")
	case 301: store_wide(out, "HTTP/1.1 301 Moved Permanently\r\n")
	case 302: store_wide(out, "HTTP/1.1 302 Found\r\n")
	case 303: store_wide(out, "HTTP/1.1 303 See Other\r\n")
	case 304: store_wide(out, "HTTP/1.1 304 Not Modified\r\n")
	case 307: store_wide(out, "HTTP/1.1 307 Temporary Redirect\r\n")
	case 308: store_wide(out, "HTTP/1.1 308 Permanent Redirect\r\n")
	case 400: store_wide(out, "HTTP/1.1 400 Bad Request\r\n")
	case 401: store_wide(out, "HTTP/1.1 401 Unauthorized\r\n")
	case 403: store_wide(out, "HTTP/1.1 403 Forbidden\r\n")
	case 404: store_wide(out, "HTTP/1.1 404 Not Found\r\n")
	case 405: store_wide(out, "HTTP/1.1 405 Method Not Allowed\r\n")
	case 408: store_wide(out, "HTTP/1.1 408 Request Timeout\r\n")
	case 411: store_wide(out, "HTTP/1.1 411 Length Required\r\n")
	case 413: store_wide(out, "HTTP/1.1 413 Content Too Large\r\n")
	case 414: store_wide(out, "HTTP/1.1 414 URI Too Long\r\n")
	case 431: store_wide(out, "HTTP/1.1 431 Request Header Fields Too Large\r\n")
	case 500: store_wide(out, "HTTP/1.1 500 Internal Server Error\r\n")
	case 501: store_wide(out, "HTTP/1.1 501 Not Implemented\r\n")
	case 503: store_wide(out, "HTTP/1.1 503 Service Unavailable\r\n")
	case 505: store_wide(out, "HTTP/1.1 505 HTTP Version Not Supported\r\n")
	case 100: store_wide(out, "HTTP/1.1 100 Continue\r\n")
	case 101: store_wide(out, "HTTP/1.1 101 Switching Protocols\r\n")
	case:
		return false
	}
	return true
}
