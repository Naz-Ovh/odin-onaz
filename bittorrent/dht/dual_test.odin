package dht

import "core:testing"
import "core:thread"
import "core:time"

make_dual_test_node :: proc(t: ^testing.T, id: Node_Id) -> (node: ^Node, bound4: Address, bound6: Address6, ok: bool) {
	node = new(Node)
	opts := Node_Options{bind4 = loopback_address(0), bind6 = loopback_address6(0), enable_ipv6 = true, query_timeout = 500 * time.Millisecond}
	bound4, bound6, ok = node_init_with_options(node, id, opts, context.allocator)
	if !testing.expect(t, ok, "dual node init failed") {
		free(node)
		return nil, Address{}, Address6{}, false
	}
	return node, bound4, bound6, true
}

@(test)
test_dual_loopback_ping_find_announce_get_peers6 :: proc(t: ^testing.T) {
	server, _, server_bound6, server_ok := make_dual_test_node(t, node_filled(2))
	if !server_ok {
		return
	}
	defer close_test_node(server)
	client, _, _, client_ok := make_dual_test_node(t, node_filled(1))
	if !client_ok {
		return
	}
	defer close_test_node(client)
	th := thread.create_and_start_with_data(rawptr(server), serve_thread)
	defer {
		node_request_stop(server)
		thread.join(th)
		thread.destroy(th)
	}
	server_contact6 := Contact6{id = node_filled(2), addr = server_bound6}
	testing.expect(t, node_ping6(client, server_contact6, 2 * time.Second), "ping6 failed")
	testing.expect(t, good_count6(&client.table6, time.tick_now()) >= 1, "server6 not verified good")
	find_resp: Response_Data
	find_ok := node_find_node6(client, server_contact6, node_filled(9), 2 * time.Second, &find_resp)
	if testing.expect(t, find_ok, "find_node6 failed") {
		testing.expect_value(t, find_resp.id, node_filled(2))
		response_data_destroy(&find_resp, client.allocator)
	}
	// want filtering over IPv6: n4-only yields no nodes6, n6-only no nodes.
	want4_resp: Response_Data
	want4_ok := node_find_node6_ex(client, server_contact6, node_filled(9), true, false, 2 * time.Second, &want4_resp)
	if testing.expect(t, want4_ok, "want4 find6 failed") {
		testing.expect(t, want4_resp.has_want && want4_resp.want_v4 && !want4_resp.want_v6, "want4 echo mismatch")
		testing.expect_value(t, len(want4_resp.nodes6), 0)
		response_data_destroy(&want4_resp, client.allocator)
	}
	want6_resp: Response_Data
	want6_ok := node_find_node6_ex(client, server_contact6, node_filled(9), false, true, 2 * time.Second, &want6_resp)
	if testing.expect(t, want6_ok, "want6 find6 failed") {
		testing.expect(t, want6_resp.has_want && want6_resp.want_v6 && !want6_resp.want_v4, "want6 echo mismatch")
		testing.expect_value(t, len(want6_resp.nodes), 0)
		response_data_destroy(&want6_resp, client.allocator)
	}
	hash := node_filled(4)
	seeds6 := []Contact6{server_contact6}
	ack, announce_ok := node_announce6(client, hash, 6881, seeds6, 3 * time.Second)
	testing.expect(t, announce_ok, "announce6 driver failed")
	testing.expect(t, ack >= 1, "no announce6 acknowledged")
	peers6: []Address6
	peers_ok := node_get_peers6(client, hash, seeds6, 3 * time.Second, &peers6, client.allocator)
	testing.expect(t, peers_ok, "get_peers6 driver failed")
	found := false
	for peer in peers6 {
		if peer.port == 6881 && peer.ip == loopback_address6(0).ip {
			found = true
		}
	}
	testing.expect(t, found, "stored peer6 not returned by get_peers6")
	if len(peers6) > 0 {
		delete(peers6, client.allocator)
	}
}
