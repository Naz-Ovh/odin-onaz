package ws

import "core:testing"

WS_TEST_URL :: #config(WS_TEST_URL, "")

@(test)
test_live_optional_handshake :: proc(t: ^testing.T) {
	if len(WS_TEST_URL) == 0 {
		return
	}
	conn, err := connect(WS_TEST_URL, CONNECT_DEFAULT, context.allocator)
	if !testing.expect(t, err == .None, "live connect failed") {
		return
	}
	defer conn_destroy(&conn)
	_ = close(&conn, 1000, "bye")
}
