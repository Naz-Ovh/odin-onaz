package ws_server

import "core:sync"
import "core:testing"
import "core:time"

// The head and the first frame arrive in two parts, cut at every possible byte. A cut inside the
// head reaches the HTTP server as a split head; a cut inside the frame reaches the codec as a
// partial frame in rest.
@(test)
test_adopt_head_and_frames_cut_at_every_byte :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	req := upgrade_request("/ws/echo")
	defer delete(req)
	frames: [64]u8
	n := len(masked_text(frames[:], "cut"))
	n += len(masked_text(frames[n:], "twice"))
	stream := make([]u8, len(req) + n)
	defer delete(stream)
	copy(stream, transmute([]u8)req)
	copy(stream[len(req):], frames[:n])
	for cut in 1 ..< len(stream) {
		c, ok := dial(t, m.port)
		if !ok {
			return
		}
		testing.expect(t, cli_send(&c, stream[:cut]))
		time.sleep(time.Millisecond)
		testing.expect(t, cli_send(&c, stream[cut:]))
		head_buf: [512]u8
		head, hok := cli_head(&c, head_buf[:])
		if !testing.expectf(t, hok && len(head) > 12 && head[9:12] == "101", "cut %d: no 101", cut) {
			cli_close(&c)
			return
		}
		expect_text_frame(t, &c, "cut")
		expect_text_frame(t, &c, "twice")
		cli_close(&c)
	}
	testing.expect_value(t, sync.atomic_load(&m.bad_user), 0)
	testing.expect(t, wait_for(&m.opens, len(stream) - 1), "every cut opened a connection")
}

// A pipelined request behind an upgrade request is not an HTTP request any more: it is frame data.
@(test)
test_adopt_pipelined_request_is_not_parsed_as_http :: proc(t: ^testing.T) {
	m: Mix
	if !start_mix(t, &m) {
		return
	}
	defer stop_mix(&m)
	c, head, ok := ws_open(t, m.port, "/ws/echo", transmute([]u8)string("GET /hello HTTP/1.1\r\nHost: x\r\n\r\n"))
	defer delete(head)
	if !ok {
		return
	}
	defer cli_close(&c)
	// The text is not a valid frame: the codec closes the connection, and no HTTP answer follows.
	payload: [64]u8
	opcode, _, rok := read_frame(&c, payload[:])
	testing.expect(t, rok && opcode == 8, "a close frame, not an HTTP answer")
}
