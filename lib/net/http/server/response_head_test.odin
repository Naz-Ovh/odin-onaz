package server

import "core:fmt"
import "core:testing"

// The fast path must produce the exact Date line, status line, framing and
// Content-Length digits for every body length, including multi-digit values.
@(test)
test_response_fast_path_exact :: proc (t: ^testing.T) {
	srv: Server
	c := Conn_State{server = &srv}
	r: Resp_State
	r.status = 200
	r.status_set = true
	r.started = true
	r.use_auto_length = true
	out: [1024]u8 = ---
	expected_buf: [256]u8 = ---
	lengths := [8]u64{0, 5, 10, 99, 100, 12345, 1_000_000_000, max(u64)}
	for length in lengths {
		checked := false
		for _ in 0 ..< 3 {
			// Snapshot the cached bytes before another call can update them.
			stamp: [29]u8
			current := format_http_date(&srv)
			if !testing.expect(t, len(current) == len(stamp)) {
				return
			}
			copy(stamp[:], current)
			date := string(stamp[:])
			testing.expect(t, date[25:] == " GMT")
			r.auto_content_length = length
			pos, err, fits := build_head_buffer(&c, &r, out[:])
			if format_http_date(&srv) != date {
				continue
			}
			if !testing.expect(t, err == .None && fits) {
				return
			}
			expected := fmt.bprintf(expected_buf[:],
				"HTTP/1.1 200 OK\r\nDate: %s\r\nContent-Length: %d\r\n\r\n", date, length)
			testing.expect_value(t, string(out[:pos]), expected)
			testing.expect_value(t, pos, len(expected))
			checked = true
			break
		}
		testing.expect(t, checked, "crossed a second boundary on every attempt")
	}
}
