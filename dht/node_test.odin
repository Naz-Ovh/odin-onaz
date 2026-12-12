package dht

import "core:testing"
import "core:thread"
import "core:time"

node_filled :: proc(byte: u8) -> Node_Id {
	id: Node_Id
	for i in 0 ..< 20 {
		id[i] = byte
	}
	return id
}

make_test_node :: proc(t: ^testing.T, id: Node_Id) -> (^Node, Address) {
	node := new(Node)
	bound, ok := node_init(node, id, loopback_address(0), 500 * time.Millisecond)
	if !testing.expect(t, ok, "node init failed") {
		free(node)
		return nil, Address{}
	}
	return node, bound
}

close_test_node :: proc(node: ^Node) {
	node_close(node)
	free(node)
}

serve_thread :: proc(data: rawptr) {
	node := cast(^Node)data
	node_run_loop(node)
}

@(test)
test_loopback_two_nodes_ping_find_announce_get_peers :: proc(t: ^testing.T) {
	server, server_bound := make_test_node(t, node_filled(2))
	if server == nil {
		return
	}
	defer close_test_node(server)
	client, client_bound := make_test_node(t, node_filled(1))
	if client == nil {
		return
	}
	defer close_test_node(client)
	th := thread.create_and_start_with_data(rawptr(server), serve_thread)

	server_contact := Contact{id = node_filled(2), addr = server_bound}

	// ping: one validated round-trip; the client table learns the server.
	testing.expect(t, node_ping(client, server_contact, 2 * time.Second), "ping failed")
	testing.expect(t, good_count(&client.table, time.tick_now()) >= 1, "server not verified good")

	// find_node: the server refers the client back once it has probed it.
	find_resp: Response_Data
	find_ok := node_find_node(client, server_contact, node_filled(9), 2 * time.Second, &find_resp)
	if testing.expect(t, find_ok, "find_node failed") {
		testing.expect_value(t, find_resp.id, node_filled(2))
		response_data_destroy(&find_resp, client.allocator)
	}

	// announce: the client learns a token via get_peers, then announces.
	hash := node_filled(4)
	seeds := []Contact{server_contact}
	ack, announce_ok := node_announce(client, hash, 6881, seeds, 3 * time.Second)
	testing.expect(t, announce_ok, "announce driver failed")
	testing.expect(t, ack >= 1, "no announce acknowledged")

	// get_peers: the server must now return the stored peer back.
	peers: []Address
	peers_ok := node_get_peers(client, hash, seeds, 3 * time.Second, &peers, client.allocator)
	testing.expect(t, peers_ok, "get_peers driver failed")
	found := false
	for peer in peers {
		if peer.port == 6881 && peer.ip == client_bound.ip {
			found = true
		}
	}
	testing.expect(t, found, "stored peer not returned by get_peers")
	if len(peers) > 0 {
		delete(peers, client.allocator)
	}

	node_request_stop(server)
	thread.join(th)
	thread.destroy(th)
}

@(test)
test_loopback_wrong_expected_id_rejected :: proc(t: ^testing.T) {
	server, server_bound := make_test_node(t, node_filled(7))
	if server == nil {
		return
	}
	defer close_test_node(server)
	client, _ := make_test_node(t, node_filled(1))
	if client == nil {
		return
	}
	defer close_test_node(client)
	th := thread.create_and_start_with_data(rawptr(server), serve_thread)
	wrong := Contact{id = node_filled(8), addr = server_bound}
	testing.expect(t, !node_ping(client, wrong, 300 * time.Millisecond), "ping with wrong expected id succeeded")
	node_request_stop(server)
	thread.join(th)
	thread.destroy(th)
}