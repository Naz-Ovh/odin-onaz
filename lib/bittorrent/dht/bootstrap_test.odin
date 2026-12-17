package dht

import "core:mem"
import "core:testing"
import "core:thread"
import "core:time"

bootstrap_fake_addr: Address

fake_bootstrap_resolver :: proc(host_port: string, allocator: mem.Allocator, out: []Node_Address) -> int {
	_ = allocator
	if host_port != "bootstrap.test:6881" || len(out) == 0 {
		return 0
	}
	out[0] = bootstrap_fake_addr
	return 1
}

@(test)
test_bootstrap_defaults_shape :: proc(t: ^testing.T) {
	testing.expect_value(t, len(DEFAULT_BOOTSTRAP), 4)
	testing.expect_value(t, DEFAULT_BOOTSTRAP[0], "router.bittorrent.com:6881")
	testing.expect_value(t, DEFAULT_BOOTSTRAP[1], "dht.transmissionbt.com:6881")
	testing.expect_value(t, DEFAULT_BOOTSTRAP[2], "router.utorrent.com:6881")
	testing.expect_value(t, DEFAULT_BOOTSTRAP[3], "dht.libtorrent.org:25401")
}

@(test)
test_bootstrap_fake_loopback_fills_table :: proc(t: ^testing.T) {
	server_b, server_b_bound := make_test_node(t, node_filled(3))
	if server_b == nil {
		return
	}
	defer close_test_node(server_b)
	server_a, server_a_bound := make_test_node(t, node_filled(2))
	if server_a == nil {
		return
	}
	defer close_test_node(server_a)
	thread_b := thread.create_and_start_with_data(rawptr(server_b), serve_thread)
	defer {
		node_request_stop(server_b)
		thread.join(thread_b)
		thread.destroy(thread_b)
	}
	thread_a := thread.create_and_start_with_data(rawptr(server_a), serve_thread)
	defer {
		node_request_stop(server_a)
		thread.join(thread_a)
		thread.destroy(thread_a)
	}
	contact_b := Contact{id = node_filled(3), addr = server_b_bound}
	if !testing.expect(t, node_ping(server_a, contact_b, 2 * time.Second), "A ping B failed") {
		return
	}
	client, _ := make_test_node(t, node_filled(1))
	if client == nil {
		return
	}
	defer close_test_node(client)
	bootstrap_fake_addr = server_a_bound
	opts := Bootstrap_Options{endpoints = []string{"bootstrap.test:6881"}, resolver = fake_bootstrap_resolver, timeout = 10 * time.Second, min_good = 2, query_timeout = time.Second}
	good, boot_ok := node_bootstrap(client, opts)
	testing.expect(t, boot_ok, "bootstrap did not reach min_good")
	testing.expect(t, good >= 2, "bootstrap good count below 2")
	testing.expect(t, good_count(&client.table, time.tick_now()) >= 2, "client table not filled by bootstrap")
}

LIVE_BOOTSTRAP_TEST :: #config(LIVE_BOOTSTRAP_TEST, false)

@(test)
test_bootstrap_live_opt_in :: proc(t: ^testing.T) {
	when LIVE_BOOTSTRAP_TEST {
		node, _ := make_test_node(t, node_filled(1))
		if node == nil {
			return
		}
		defer close_test_node(node)
		good, ok := node_bootstrap(node, Bootstrap_Options{timeout = 20 * time.Second})
		testing.expect(t, ok && good >= 1, "live bootstrap found no good nodes")
	}
}
