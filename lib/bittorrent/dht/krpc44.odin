package dht

// BEP 42/44/51 wire extensions: the top-level `ip` field, the get
// and put queries and responses, sample_infohashes, and the full
// response encoder that carries them all. Classic BEP 5/BEP 32
// encoding stays in krpc.odin; send_response_to delegates here so
// every response also carries the recipient's `ip`.

import "core:mem"
import bencode "onaz:bittorrent/bencode"

MAX_SAMPLES :: 64

// Response_Data is the decoded `r` dict: nodes and peer values are
// validated copies (unusable compact addresses are dropped, as in
// Rust). The BEP 44/51 fields stay zero for classic responses.
Response_Data :: struct {
	id:          Node_Id,
	nodes:       []Contact,
	peers:       []Address,
	token:       []u8,
	nodes6:      []Contact6,
	peers6:      []Address6,
	want_v4:     bool,
	want_v6:     bool,
	has_want:    bool,
	value:       []u8,
	has_value:   bool,
	pubkey:      [ITEM_PUBKEY_SIZE]u8,
	has_pubkey:  bool,
	seq:         i64,
	has_seq:     bool,
	sig:         [ITEM_SIG_SIZE]u8,
	has_sig:     bool,
	interval:    i64,
	num:         i64,
	has_num:     bool,
	samples:     []u8,
	has_samples: bool,
	ip:          Address,
	has_ip:      bool,
	ip6:         Address6,
	has_ip6:     bool,
}

// Message is one decoded KRPC packet. All slices are owned copies.
// ip/ip6 carry the BEP 42 top-level `ip` field (the sender's view of
// the requestor's address) when present and well formed.
Message :: struct {
	kind:       Message_Kind,
	tx:         []u8,
	sender:     Node_Id,
	query:      Query,
	response:   Response_Data,
	error_code: i64,
	error_text: []u8,
	read_only:  bool,
	ip:         Address,
	has_ip:     bool,
	ip6:        Address6,
	has_ip6:    bool,
}

// Response_Extra carries the BEP 44 item and BEP 51 sample fields of
// one response. value is the exact encoded bencode, borrowed.
Response_Extra :: struct {
	value:       []u8,
	has_value:   bool,
	pubkey:      [ITEM_PUBKEY_SIZE]u8,
	has_pubkey:  bool,
	seq:         i64,
	has_seq:     bool,
	sig:         [ITEM_SIG_SIZE]u8,
	has_sig:     bool,
	interval:    i64,
	has_interval: bool,
	num:         i64,
	has_num:     bool,
	samples:     []u8,
	has_samples: bool,
}

get_item_query :: proc(target: Node_Id) -> Query {
	return Query{kind = .Get_Item, target = target}
}

get_item_query_seq :: proc(target: Node_Id, seq: i64) -> Query {
	return Query{kind = .Get_Item, target = target, seq = seq, has_seq = true}
}

put_item_query_immutable :: proc(encoded_value: []u8, token: []u8) -> Query {
	return Query{kind = .Put_Item, value = encoded_value, token = token}
}

put_item_query_mutable :: proc(encoded_value: []u8, token: []u8, pubkey: [ITEM_PUBKEY_SIZE]u8, salt: []u8, seq: i64, sig: [ITEM_SIG_SIZE]u8, cas: i64, has_cas: bool) -> Query {
	q := Query{kind = .Put_Item, value = encoded_value, token = token, pubkey = pubkey, has_pubkey = true, salt = salt, seq = seq, has_seq = true, sig = sig, has_sig = true, cas = cas, has_cas = has_cas}
	return q
}

sample_infohashes_query :: proc(target: Node_Id) -> Query {
	return Query{kind = .Sample_Infohashes, target = target}
}

// dict_int_strict returns the integer for key and whether it was
// present; ok=false when present with the wrong type.
dict_int_strict :: proc(d: ^bencode.Dict, key: string) -> (value: i64, present: bool, ok: bool) {
	v := bencode.dict_get(d, key)
	if v == nil {
		return 0, false, true
	}
	n, is_int := bencode.value_as_int(v^)
	if !is_int {
		return 0, true, false
	}
	return n, true, true
}

// decode_top_level_ip reads the BEP 42 `ip` field. A malformed or
// unusable value is ignored (the field is advisory; dropping the
// whole packet over it would hurt interop for no gain).
decode_top_level_ip :: proc(dict: ^bencode.Dict, msg: ^Message) {
	raw, present, strict_ok := dict_bytes_strict(dict, "ip")
	if !present || !strict_ok {
		return
	}
	if len(raw) == 6 {
		if addr, addr_ok := parse_compact_address(raw); addr_ok {
			msg.ip = addr
			msg.has_ip = true
		}
		return
	}
	if len(raw) == COMPACT6_PEER_SIZE {
		if addr, addr_ok := parse_compact_address6(raw); addr_ok {
			msg.ip6 = addr
			msg.has_ip6 = true
		}
	}
}

decode_get_query :: proc(args: ^bencode.Dict, msg: ^Message, allocator: mem.Allocator) -> bool {
	target, target_ok := dict_id(args, "target")
	if !target_ok {
		return false
	}
	seq, seq_present, seq_ok := dict_int_strict(args, "seq")
	if !seq_ok {
		return false
	}
	msg.query.kind = .Get_Item
	msg.query.target = target
	msg.query.seq = seq
	msg.query.has_seq = seq_present
	return true
}

decode_sample_query :: proc(args: ^bencode.Dict, msg: ^Message, allocator: mem.Allocator) -> bool {
	target, target_ok := dict_id(args, "target")
	if !target_ok {
		return false
	}
	msg.query.kind = .Sample_Infohashes
	msg.query.target = target
	return true
}

// decode_put_query decodes a BEP 44 put. The `v` value is cloned
// from its exact wire span (args.raw) so hashing and signature
// verification never depend on a re-encoding. Lengths that violate
// the BEP 44 item rules still decode; the answering node rejects
// them with the proper error code instead of dropping the packet.
decode_put_query :: proc(args: ^bencode.Dict, msg: ^Message, allocator: mem.Allocator) -> bool {
	token_bytes, token_present, token_ok := dict_bytes_strict(args, "token")
	if !token_present || !token_ok || len(token_bytes) > TOKEN_MAX_SIZE {
		return false
	}
	raw_v, has_v := bencode.find_raw_dict_value(args.raw, "v")
	if !has_v {
		return false
	}
	seq, seq_present, seq_ok := dict_int_strict(args, "seq")
	cas, cas_present, cas_ok := dict_int_strict(args, "cas")
	if !seq_ok || !cas_ok {
		return false
	}
	msg.query.kind = .Put_Item
	msg.query.token = clone_bytes(token_bytes, allocator)
	msg.query.value = clone_bytes(raw_v, allocator)
	msg.query.seq = seq
	msg.query.has_seq = seq_present
	msg.query.cas = cas
	msg.query.has_cas = cas_present
	return decode_put_mutable_fields(args, msg, allocator)
}

decode_put_mutable_fields :: proc(args: ^bencode.Dict, msg: ^Message, allocator: mem.Allocator) -> bool {
	k_bytes, k_present, k_ok := dict_bytes_strict(args, "k")
	if !k_ok || (k_present && len(k_bytes) != ITEM_PUBKEY_SIZE) {
		return false
	}
	sig_bytes, sig_present, sig_ok := dict_bytes_strict(args, "sig")
	if !sig_ok || (sig_present && len(sig_bytes) != ITEM_SIG_SIZE) {
		return false
	}
	salt_bytes, salt_present, salt_ok := dict_bytes_strict(args, "salt")
	if !salt_ok || (salt_present && len(salt_bytes) > ITEM_SALT_MAX) {
		return false
	}
	if k_present {
		if !msg.query.has_seq || !sig_present {
			return false
		}
		copy(msg.query.pubkey[:], k_bytes)
		msg.query.has_pubkey = true
		copy(msg.query.sig[:], sig_bytes)
		msg.query.has_sig = true
	}
	msg.query.salt = clone_bytes(salt_bytes, allocator)
	return true
}

decode_response_item :: proc(args: ^bencode.Dict, msg: ^Message, allocator: mem.Allocator) -> bool {
	if raw_v, has_v := bencode.find_raw_dict_value(args.raw, "v"); has_v {
		msg.response.value = clone_bytes(raw_v, allocator)
		msg.response.has_value = true
	}
	k_bytes, k_present, k_ok := dict_bytes_strict(args, "k")
	if !k_ok || (k_present && len(k_bytes) != ITEM_PUBKEY_SIZE) {
		return false
	}
	if k_present {
		copy(msg.response.pubkey[:], k_bytes)
		msg.response.has_pubkey = true
	}
	sig_bytes, sig_present, sig_ok := dict_bytes_strict(args, "sig")
	if !sig_ok || (sig_present && len(sig_bytes) != ITEM_SIG_SIZE) {
		return false
	}
	if sig_present {
		copy(msg.response.sig[:], sig_bytes)
		msg.response.has_sig = true
	}
	seq, seq_present, seq_ok := dict_int_strict(args, "seq")
	if !seq_ok || (seq_present && seq < 0) {
		return false
	}
	msg.response.seq = seq
	msg.response.has_seq = seq_present
	return true
}

decode_response_sample :: proc(args: ^bencode.Dict, msg: ^Message, allocator: mem.Allocator) -> bool {
	interval, interval_present, interval_ok := dict_int_strict(args, "interval")
	num, num_present, num_ok := dict_int_strict(args, "num")
	if !interval_ok || !num_ok || (interval_present && (interval < 0 || interval > 21600)) || (num_present && num < 0) {
		return false
	}
	msg.response.interval = interval
	msg.response.num = num
	msg.response.has_num = num_present
	raw, present, strict_ok := dict_bytes_strict(args, "samples")
	if !present {
		return strict_ok
	}
	if !strict_ok || len(raw) % NODE_ID_SIZE != 0 || len(raw) / NODE_ID_SIZE > MAX_SAMPLES {
		return false
	}
	msg.response.samples = clone_bytes(raw, allocator)
	msg.response.has_samples = true
	return true
}

// value_is_canonical reports whether raw is the canonical encoding
// of its value (re-encoding the decoded value reproduces it). BEP 44
// storing nodes must reject non-canonical `v` payloads.
value_is_canonical :: proc(raw: []u8, allocator: mem.Allocator) -> bool {
	if len(raw) == 0 || len(raw) > ITEM_VALUE_MAX {
		return false
	}
	v, derr := bencode.decode(raw, allocator)
	if derr.kind != .None {
		return false
	}
	defer bencode.value_destroy(v, allocator)
	enc, eerr := bencode.encode(v, allocator)
	if eerr.kind != .None {
		return false
	}
	defer delete(enc, allocator)
	return slice_bytes_equal(enc, raw)
}

// decode_value_temp decodes an encoded-value span into a temporary
// Value for embedding in an outgoing dict. The caller destroys it.
decode_value_temp :: proc(raw: []u8, allocator: mem.Allocator) -> (bencode.Value, bool) {
	if len(raw) == 0 || len(raw) > ITEM_VALUE_MAX {
		return nil, false
	}
	v, derr := bencode.decode(raw, allocator)
	if derr.kind != .None {
		return nil, false
	}
	return v, true
}

// encode_query_any encodes any query kind: the classic BEP 5 kinds
// delegate to encode_query; get/put/sample_infohashes are built here.
encode_query_any :: proc(buf: ^[dynamic]u8, tx: []u8, sender: Node_Id, query: Query, allocator := context.allocator) -> bool {
	if query.kind != .Get_Item && query.kind != .Put_Item && query.kind != .Sample_Infohashes {
		return encode_query(buf, tx, sender, query, allocator)
	}
	return encode_query44(buf, tx, sender, query, allocator)
}

encode_query44 :: proc(buf: ^[dynamic]u8, tx: []u8, sender: Node_Id, query: Query, allocator: mem.Allocator) -> bool {
	sender_id := sender
	target_id := query.target
	args_buf: [9]bencode.Dict_Entry
	args_count := 0
	args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("id"), value = sender_id[:]}
	args_count += 1
	value_temp: bencode.Value
	defer if value_temp != nil {
		bencode.value_destroy(value_temp, allocator)
	}
	if query.kind == .Put_Item {
		decoded, decoded_ok := decode_value_temp(query.value, allocator)
		if !decoded_ok {
			clear(buf)
			return false
		}
		value_temp = decoded
		args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("token"), value = query.token}
		args_count += 1
		args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("v"), value = value_temp}
		args_count += 1
		if query.has_pubkey {
			pubkey_local := query.pubkey
			sig_local := query.sig
			args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("k"), value = pubkey_local[:]}
			args_count += 1
			args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("seq"), value = query.seq}
			args_count += 1
			args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("sig"), value = sig_local[:]}
			args_count += 1
			if len(query.salt) > 0 {
				args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("salt"), value = query.salt}
				args_count += 1
			}
			if query.has_cas {
				args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("cas"), value = query.cas}
				args_count += 1
			}
		}
	} else {
		args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("target"), value = target_id[:]}
		args_count += 1
		if query.kind == .Get_Item && query.has_seq {
			args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("seq"), value = query.seq}
			args_count += 1
		}
	}
	name := "get" if query.kind == .Get_Item else ("put" if query.kind == .Put_Item else "sample_infohashes")
	outer_buf: [4]bencode.Dict_Entry
	outer_buf[0] = bencode.Dict_Entry{key = bytes_of("a"), value = bencode.Dict{entries = args_buf[:args_count]}}
	outer_buf[1] = bencode.Dict_Entry{key = bytes_of("q"), value = bytes_of(name)}
	outer_buf[2] = bencode.Dict_Entry{key = bytes_of("t"), value = tx}
	outer_buf[3] = bencode.Dict_Entry{key = bytes_of("y"), value = bytes_of("q")}
	ok, _ := encode_outer(buf, outer_buf[:], allocator)
	return ok
}

// encode_response_full writes an `r` packet with the classic fields
// (nodes/peers/token/want, mirroring encode_response_ex) plus the
// BEP 44 item fields, the BEP 51 sample fields, and the BEP 42
// top-level `ip` when recipient_ip is non-empty (6-byte IPv4 or
// 18-byte IPv6 compact form). Nodes ride along whenever there are
// no peers, as in encode_response_ex.
encode_response_full :: proc(buf: ^[dynamic]u8, tx: []u8, sender: Node_Id, nodes: []Contact, nodes6: []Contact6, peers: []Address, peers6: []Address6, token: []u8, has_token: bool, want_v4: bool, want_v6: bool, has_want: bool, extra: Response_Extra, recipient_ip: []u8, allocator := context.allocator) -> bool {
	sender_id := sender
	value_temp: bencode.Value
	if extra.has_value {
		decoded, decoded_ok := decode_value_temp(extra.value, allocator)
		if !decoded_ok {
			clear(buf)
			return false
		}
		value_temp = decoded
	}
	defer if value_temp != nil {
		bencode.value_destroy(value_temp, allocator)
	}
	r_buf: [13]bencode.Dict_Entry
	r_count := 0
	r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("id"), value = sender_id[:]}
	r_count += 1
	has_peers := len(peers) > 0 || len(peers6) > 0
	raw_nodes: [MAX_ENCODED_NODES * 26]u8
	raw_nodes_used := 0
	if !has_peers {
		shown := min(len(nodes), MAX_ENCODED_NODES)
		for i in 0 ..< shown {
			compact := compact_node(nodes[i])
			copy(raw_nodes[raw_nodes_used:raw_nodes_used + 26], compact[:])
			raw_nodes_used += 26
		}
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("nodes"), value = raw_nodes[:raw_nodes_used]}
		r_count += 1
	}
	raw_nodes6: [MAX_ENCODED_NODES6 * COMPACT6_NODE_SIZE]u8
	raw_nodes6_used := 0
	if len(nodes6) > 0 && !has_peers {
		shown6 := min(len(nodes6), MAX_ENCODED_NODES6)
		for i in 0 ..< shown6 {
			compact6 := compact_node6(nodes6[i])
			copy(raw_nodes6[raw_nodes6_used:raw_nodes6_used + COMPACT6_NODE_SIZE], compact6[:])
			raw_nodes6_used += COMPACT6_NODE_SIZE
		}
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("nodes6"), value = raw_nodes6[:raw_nodes6_used]}
		r_count += 1
	}
	if has_token {
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("token"), value = token}
		r_count += 1
	}
	if has_peers {
		raw_peers: [MAX_ENCODED_PEERS][6]u8
		raw_peers6: [MAX_ENCODED_PEERS][COMPACT6_PEER_SIZE]u8
		peer_items: [MAX_ENCODED_PEERS]bencode.Value
		shown := 0
		for i in 0 ..< min(len(peers), MAX_ENCODED_PEERS) {
			raw_peers[shown] = compact_address(peers[i])
			peer_items[shown] = raw_peers[shown][:]
			shown += 1
		}
		for i in 0 ..< min(len(peers6), MAX_ENCODED_PEERS) {
			if shown >= MAX_ENCODED_PEERS {
				break
			}
			raw_peers6[i] = compact_address6(peers6[i])
			peer_items[shown] = raw_peers6[i][:]
			shown += 1
		}
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("values"), value = bencode.List{items = peer_items[:shown]}}
		r_count += 1
	}
	extra_pubkey := extra.pubkey
	extra_sig := extra.sig
	if extra.has_value {
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("v"), value = value_temp}
		r_count += 1
	}
	if extra.has_pubkey {
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("k"), value = extra_pubkey[:]}
		r_count += 1
	}
	if extra.has_seq {
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("seq"), value = extra.seq}
		r_count += 1
	}
	if extra.has_sig {
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("sig"), value = extra_sig[:]}
		r_count += 1
	}
	if extra.has_interval {
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("interval"), value = extra.interval}
		r_count += 1
	}
	if extra.has_num {
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("num"), value = extra.num}
		r_count += 1
	}
	if extra.has_samples {
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("samples"), value = extra.samples}
		r_count += 1
	}
	if has_want {
		want_items: [2]bencode.Value
		want_count := 0
		if want_v4 {
			want_items[want_count] = bytes_of("n4")
			want_count += 1
		}
		if want_v6 {
			want_items[want_count] = bytes_of("n6")
			want_count += 1
		}
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("want"), value = bencode.List{items = want_items[:want_count]}}
		r_count += 1
	}
	outer_buf: [5]bencode.Dict_Entry
	outer_buf[0] = bencode.Dict_Entry{key = bytes_of("r"), value = bencode.Dict{entries = r_buf[:r_count]}}
	outer_buf[1] = bencode.Dict_Entry{key = bytes_of("t"), value = tx}
	outer_buf[2] = bencode.Dict_Entry{key = bytes_of("v"), value = protocol_version()}
	outer_buf[3] = bencode.Dict_Entry{key = bytes_of("y"), value = bytes_of("r")}
	outer_count := 4
	if len(recipient_ip) == 6 || len(recipient_ip) == COMPACT6_PEER_SIZE {
		outer_buf[outer_count] = bencode.Dict_Entry{key = bytes_of("ip"), value = recipient_ip}
		outer_count += 1
	}
	ok, _ := encode_outer(buf, outer_buf[:outer_count], allocator)
	return ok
}

