package dht

// Server side of BEP 42/44/51: answers get, put and
// sample_infohashes queries on either family socket. Token checks
// and error replies follow the BEP 44 error table: 203 invalid,
// 205 value too big, 206 bad signature, 207 salt too big,
// 301 cas mismatch, 302 stale seq.

import "core:crypto"
import "core:time"

SAMPLE_INTERVAL :: 3600
SAMPLE_MAX_OUT :: 24

// recipient_ip_bytes renders a destination in compact wire form
// (6-byte IPv4 or 18-byte IPv6) into buf, for the BEP 42 ip field.
recipient_ip_bytes :: proc(to: Node_Address, buf: ^[COMPACT6_PEER_SIZE]u8) -> []u8 {
	switch dest in to {
	case Address:
		compact := compact_address(dest)
		copy(buf[:6], compact[:])
		return buf[:6]
	case Address6:
		compact := compact_address6(dest)
		copy(buf[:], compact[:])
		return buf[:COMPACT6_PEER_SIZE]
	}
	return nil
}

send_error_to :: proc(node: ^Node, tx: []u8, to: Node_Address, code: i64, text: string) -> bool {
	switch dest in to {
	case Address:
		return send_error(node, tx, dest, code, text)
	case Address6:
		return send_error6(node, tx, dest, code, text)
	}
	return false
}

send_response44_to :: proc(node: ^Node, tx: []u8, to: Node_Address, nodes: []Contact, nodes6: []Contact6, token: []u8, has_token: bool, want_v4: bool, want_v6: bool, has_want: bool, extra: Response_Extra) -> bool {
	ip_bytes: [COMPACT6_PEER_SIZE]u8
	recipient_ip := recipient_ip_bytes(to, &ip_bytes)
	if !encode_response_full(&node.out, tx, node.id, nodes, nodes6, nil, nil, token, has_token, want_v4, want_v6, has_want, extra, recipient_ip, node.allocator) {
		return false
	}
	switch dest in to {
	case Address:
		return node_send(node, node.out[:], dest)
	case Address6:
		return node_send6(node, node.out[:], dest)
	}
	return false
}

// node_answer44 handles the BEP 44/51 queries for both families;
// token issue/verify uses the sender family the query arrived on.
node_answer44 :: proc(node: ^Node, msg: ^Message, to: Node_Address, from6: bool) -> bool {
	switch msg.query.kind {
	case .Get_Item:
		return answer_get_item(node, msg, to, from6)
	case .Put_Item:
		return answer_put_item(node, msg, to, from6)
	case .Sample_Infohashes:
		return answer_sample_infohashes(node, msg, to, from6)
	case .Ping, .Find_Node, .Get_Peers, .Announce_Peer, .Unknown:
		return false
	}
	return false
}

answer44_nodes :: proc(node: ^Node, msg: ^Message, to: Node_Address, from6: bool, target: Node_Id, now: time.Tick, scratch4: []Contact, scratch6: []Contact6) -> (nodes: []Contact, nodes6: []Contact6, want_v4: bool, want_v6: bool) {
	want_v4, want_v6 = answer_want(msg.query, from6)
	nodes, nodes6 = answer_nodes(node, target, now, want_v4, want_v6, scratch4, scratch6)
	return nodes, nodes6, want_v4, want_v6
}

answer_get_item :: proc(node: ^Node, msg: ^Message, to: Node_Address, from6: bool) -> bool {
	now := time.tick_now()
	scratch_nodes: [BUCKET_K]Contact
	scratch_nodes6: [BUCKET_K]Contact6
	nodes, nodes6, want_v4, want_v6 := answer44_nodes(node, msg, to, from6, msg.query.target, now, scratch_nodes[:], scratch_nodes6[:])
	extra: Response_Extra
	item: Stored_Item
	has_item := item_store_get(&node.items, msg.query.target, now, &item)
	if has_item {
		omit_value := item.mutable && msg.query.has_seq && item.seq <= msg.query.seq
		if item.mutable && !omit_value {
			extra.pubkey = item.pubkey
			extra.has_pubkey = true
			extra.sig = item.sig
			extra.has_sig = true
		}
		if item.mutable {
			extra.seq = item.seq
			extra.has_seq = true
		}
		if !omit_value {
			extra.value = item.value
			extra.has_value = true
		}
	}
	token_buf: [TOKEN_SIZE]u8
	has_token := answer44_issue_token(node, to, now, token_buf[:])
	sent := send_response44_to(node, msg.tx, to, nodes, nodes6, token_buf[:], has_token, want_v4, want_v6, msg.query.has_want, extra)
	if has_item {
		item_destroy(&item, node.allocator)
	}
	return sent
}

answer44_issue_token :: proc(node: ^Node, to: Node_Address, now: time.Tick, out: []u8) -> bool {
	switch dest in to {
	case Address:
		return token_issue(&node.tokens, dest.ip, now, out)
	case Address6:
		return token_issue6(&node.tokens, dest.ip, now, out)
	}
	return false
}

answer44_verify_token :: proc(node: ^Node, to: Node_Address, token: []u8, now: time.Tick) -> bool {
	switch dest in to {
	case Address:
		return token_verify(&node.tokens, dest.ip, token, now)
	case Address6:
		return token_verify6(&node.tokens, dest.ip, token, now)
	}
	return false
}

answer_put_item :: proc(node: ^Node, msg: ^Message, to: Node_Address, from6: bool) -> bool {
	now := time.tick_now()
	if len(msg.query.value) > ITEM_VALUE_MAX {
		return send_error_to(node, msg.tx, to, 205, "value too big")
	}
	if len(msg.query.salt) > ITEM_SALT_MAX {
		return send_error_to(node, msg.tx, to, 207, "salt too big")
	}
	if !answer44_verify_token(node, to, msg.query.token, now) {
		return send_error_to(node, msg.tx, to, 203, "Invalid token")
	}
	if !value_is_canonical(msg.query.value, node.allocator) {
		return send_error_to(node, msg.tx, to, 203, "non-canonical value")
	}
	item := Stored_Item{value = msg.query.value, salt = msg.query.salt, pubkey = msg.query.pubkey, seq = msg.query.seq, sig = msg.query.sig}
	target: Node_Id
	if msg.query.has_pubkey {
		item.mutable = true
		t, target_ok := item_target_mutable(msg.query.pubkey, msg.query.salt)
		if !target_ok {
			return send_error_to(node, msg.tx, to, 207, "salt too big")
		}
		target = t
	} else {
		t, target_ok := item_target_immutable(msg.query.value)
		if !target_ok {
			return send_error_to(node, msg.tx, to, 203, "invalid value")
		}
		target = t
	}
	item.target = target
	scratch_nodes: [BUCKET_K]Contact
	scratch_nodes6: [BUCKET_K]Contact6
	nodes, nodes6, want_v4, want_v6 := answer44_nodes(node, msg, to, from6, target, now, scratch_nodes[:], scratch_nodes6[:])
	result := item_store_put(&node.items, item, target, msg.query.has_cas, msg.query.cas, now)
	switch result {
	case .Stored:
		return send_response44_to(node, msg.tx, to, nodes, nodes6, nil, false, want_v4, want_v6, msg.query.has_want, Response_Extra{})
	case .Too_Big:
		return send_error_to(node, msg.tx, to, 205, "value too big")
	case .Bad_Salt:
		return send_error_to(node, msg.tx, to, 207, "salt too big")
	case .Bad_Signature:
		return send_error_to(node, msg.tx, to, 206, "invalid signature")
	case .Cas_Mismatch:
		return send_error_to(node, msg.tx, to, 301, "cas mismatch")
	case .Seq_Stale:
		return send_error_to(node, msg.tx, to, 302, "sequence less than current")
	case .Invalid:
		return send_error_to(node, msg.tx, to, 203, "invalid put")
	}
	return false
}

answer_sample_infohashes :: proc(node: ^Node, msg: ^Message, to: Node_Address, from6: bool) -> bool {
	now := time.tick_now()
	scratch_nodes: [BUCKET_K]Contact
	scratch_nodes6: [BUCKET_K]Contact6
	nodes, nodes6, want_v4, want_v6 := answer44_nodes(node, msg, to, from6, msg.query.target, now, scratch_nodes[:], scratch_nodes6[:])
	samples, num := sample_infohashes_of(node, now)
	defer delete(samples, node.allocator)
	extra := Response_Extra{interval = SAMPLE_INTERVAL, has_interval = true, num = i64(num), has_num = true, samples = samples, has_samples = true}
	return send_response44_to(node, msg.tx, to, nodes, nodes6, nil, false, want_v4, want_v6, msg.query.has_want, extra)
}

// sample_infohashes_of reservoir-samples up to SAMPLE_MAX_OUT of
// the distinct infohashes with stored peers (either family),
// returning concatenated 20-byte samples and the distinct count.
// Workspace is bounded by the peer stores (STORE_MAX_HASHES each).
sample_infohashes_of :: proc(node: ^Node, now: time.Tick) -> (samples: []u8, num: int) {
	peer_store_expire(&node.store, now)
	peer_store6_expire(&node.store6, now)
	if len(node.store.entries) + len(node.store6.entries) == 0 {
		return nil, 0
	}
	seen := make([dynamic]Node_Id, 0, node.allocator)
	defer delete(seen)
	for entry in node.store.entries {
		if !id_list_contains(seen[:], entry.hash) {
			_, _ = append(&seen, entry.hash)
		}
	}
	for entry in node.store6.entries {
		if !id_list_contains(seen[:], entry.hash) {
			_, _ = append(&seen, entry.hash)
		}
	}
	num = len(seen)
	want := min(num, SAMPLE_MAX_OUT)
	sampled := make([dynamic]Node_Id, 0, node.allocator)
	defer delete(sampled)
	for i in 0 ..< num {
		if len(sampled) < want {
			_, _ = append(&sampled, seen[i])
			continue
		}
		if int(read_rand_u16()) % (num + 1 - i) == 0 {
			slot := int(read_rand_u16()) % len(sampled)
			sampled[slot] = seen[i]
		}
	}
	out := make([]u8, len(sampled) * NODE_ID_SIZE, node.allocator)
	for i in 0 ..< len(sampled) {
		sampled_id := sampled[i]
		copy(out[i * NODE_ID_SIZE:(i + 1) * NODE_ID_SIZE], sampled_id[:])
	}
	return out, num
}

id_list_contains :: proc(list: []Node_Id, id: Node_Id) -> bool {
	for existing in list {
		if existing == id {
			return true
		}
	}
	return false
}

read_rand_u16 :: proc() -> u16 {
	b: [2]u8
	crypto.rand_bytes(b[:])
	return (u16(b[0]) << 8) | u16(b[1])
}

// live_peer_hashes is the distinct-hash count across both stores.
live_peer_hashes :: proc(node: ^Node, now: time.Tick) -> int {
	if node == nil {
		return 0
	}
	_, num := sample_infohashes_of(node, now)
	return num
}
