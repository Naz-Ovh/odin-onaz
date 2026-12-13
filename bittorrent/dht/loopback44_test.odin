package dht

import "core:testing"
import "core:thread"
import "core:time"

@(test)
test_loopback_bep44_put_get_and_sample :: proc(t: ^testing.T) {
	server, server_bound := make_test_node(t, node_filled(2))
	if server == nil { return }
	defer close_test_node(server)
	client, _ := make_test_node(t, node_filled(1))
	if client == nil { return }
	defer close_test_node(client)
	th := thread.create_and_start_with_data(rawptr(server), serve_thread)
	defer {
		node_request_stop(server)
		thread.join(th)
		thread.destroy(th)
	}
	server_contact := Contact{id = node_filled(2), addr = server_bound}
	seeds := []Contact{server_contact}

	// Immutable put then get through the public drivers.
	value := bytes_of("12:Hello World!")
	target, target_ok := item_target_immutable(value)
	if !testing.expect(t, target_ok, "immutable target failed") { return }
	ack, put_ok := node_put_immutable(client, value, seeds, 3 * time.Second)
	testing.expect(t, put_ok, "immutable put driver failed")
	testing.expect(t, ack >= 1, "immutable put not acknowledged")
	got: Stored_Item
	if testing.expect(t, node_get_item(client, target, seeds, 3 * time.Second, &got), "immutable get failed") {
		defer item_destroy(&got)
		testing.expect(t, slice_bytes_equal(got.value, value), "immutable value mismatch")
		testing.expect(t, !got.mutable, "immutable item marked mutable")
	}

	// Mutable put at seq 1, read back, then seq 2 replaces it.
	seed := bep44_seed_bytes(t)
	defer delete(seed)
	pubkey, _ := mutable_item_pubkey(seed)
	mtarget, _ := item_target_mutable(pubkey, nil)
	ack1, ok1 := node_put_mutable(client, seed, nil, 1, value, seeds, 3 * time.Second)
	testing.expect(t, ok1 && ack1 >= 1, "mutable seq1 put failed")
	mgot: Stored_Item
	if testing.expect(t, node_get_item(client, mtarget, seeds, 3 * time.Second, &mgot), "mutable get failed") {
		defer item_destroy(&mgot)
		testing.expect_value(t, mgot.seq, i64(1))
		testing.expect(t, slice_bytes_equal(mgot.value, value), "mutable value mismatch")
	}
	value2 := bytes_of("5:again")
	ack2, ok2 := node_put_mutable(client, seed, nil, 2, value2, seeds, 3 * time.Second)
	testing.expect(t, ok2 && ack2 >= 1, "mutable seq2 put failed")
	mgot2: Stored_Item
	if testing.expect(t, node_get_item(client, mtarget, seeds, 3 * time.Second, &mgot2), "mutable seq2 get failed") {
		defer item_destroy(&mgot2)
		testing.expect_value(t, mgot2.seq, i64(2))
		testing.expect(t, slice_bytes_equal(mgot2.value, value2), "mutable seq2 value mismatch")
	}

	// Salted mutable item via the salt-aware get.
	salt := bytes_of("foobar")
	starget, _ := item_target_mutable(pubkey, salt)
	acks, oks := node_put_mutable(client, seed, salt, 1, value, seeds, 3 * time.Second)
	testing.expect(t, oks && acks >= 1, "salted put failed")
	sgot: Stored_Item
	if testing.expect(t, node_get_item_ex(client, starget, salt, seeds, 3 * time.Second, &sgot), "salted get failed") {
		defer item_destroy(&sgot)
		testing.expect(t, slice_bytes_equal(sgot.value, value), "salted value mismatch")
	}

	// BEP 51: announce a peer for one hash, then sample the server.
	hash := node_filled(4)
	acka, anna_ok := node_announce(client, hash, 6881, seeds, 3 * time.Second)
	testing.expect(t, anna_ok && acka >= 1, "announce failed")
	sample: Sample_Result
	if testing.expect(t, node_sample_infohashes(client, server_contact, node_filled(9), 3 * time.Second, &sample), "sample failed") {
		defer sample_result_destroy(&sample)
		testing.expect(t, sample.num >= 1, "sample num empty")
		testing.expect(t, sample.interval >= 0 && sample.interval <= 21600, "sample interval out of range")
		found := false
		for s in sample.samples {
			if s == hash { found = true }
		}
		testing.expect(t, found, "announced hash not in samples")
	}

	// Malformed packets fed straight to the server are dropped.
	buf := make_buf()
	defer delete(buf)
	query := put_item_query_immutable(value, bytes_of("tok"))
	if testing.expect(t, encode_query_any(&buf, []u8{7}, node_filled(1), query), "encode malformed source failed") {
		for end in 0 ..< len(buf) {
			accepted := node_handle_packet(server, buf[:end], server_bound)
			testing.expect(t, !accepted, "truncated put accepted by server")
		}
	}
}
