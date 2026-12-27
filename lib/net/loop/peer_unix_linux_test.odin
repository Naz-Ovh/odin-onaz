#+build linux
package loop

import "core:os"
import "core:testing"

@(test)
test_peer_address_of_a_unix_client :: proc(t: ^testing.T) {
	l: Loop
	testing.expect_value(t, loop_init(&l, 8), .None)
	defer loop_destroy(&l)
	path := "/tmp/onaz-loop-peer.sock"
	_ = os.remove(path)
	defer _ = os.remove(path)
	st: Peer_State
	l.user_data = &st
	server := Context{max_backpressure = 1024, on_open = peer_on_open}
	client := Context{max_backpressure = 1024}
	lis, err := listen_unix(&l, &server, path)
	testing.expect_value(t, err, .None)
	if err != .None {
		return
	}
	_, err = connect_unix(&l, &client, path)
	testing.expect_value(t, err, .None)
	peer_wait(&l, &st)
	testing.expect_value(t, st.seen, 1)
	testing.expect_value(t, st.err, Error.None)
	testing.expect(t, st.unix, "a Unix socket peer says unix")
	testing.expect(t, st.addr == nil, "a Unix socket peer has no IP address")
	close(&l, lis)
	for l.active > 0 {
		_ = loop_run_once(&l, 100)
	}
}
