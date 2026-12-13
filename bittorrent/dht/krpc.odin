package dht

// KRPC wire codec (BEP 5) over onaz:bittorrent/bencode. Encoding writes into a
// caller-owned dynamic buffer (cleared first, as in the Rust codec);
// decoding copies the fields it keeps into freshly allocated slices the
// caller releases with message_destroy.

import "core:mem"
import "core:net"
import bencode "onaz:bittorrent/bencode"

MAX_RESPONSE_NODES :: 32
MAX_RESPONSE_PEERS :: 64
MAX_ENCODED_NODES :: 8
MAX_ENCODED_PEERS :: 50
MAX_RESPONSE_NODES6 :: 32
MAX_ENCODED_NODES6 :: 8
COMPACT6_PEER_SIZE :: 18
COMPACT6_NODE_SIZE :: 38

bytes_of :: proc "contextless" (s: string) -> []u8 {
	return transmute([]u8)s
}

id_from_bytes :: proc(bytes: []u8) -> (id: Node_Id, ok: bool) {
	if len(bytes) != NODE_ID_SIZE {
		return Node_Id{}, false
	}
	copy(id[:], bytes)
	return id, true
}

// compact_address encodes addr as 6 bytes: 4-byte IPv4 + 2-byte BE port.
compact_address :: proc(addr: Address) -> [6]u8 {
	out: [6]u8
	for i in 0 ..< 4 {
		out[i] = addr.ip[i]
	}
	out[4] = u8(addr.port >> 8)
	out[5] = u8(addr.port)
	return out
}

// parse_compact_address decodes 6 compact bytes; invalid addresses fail.
parse_compact_address :: proc(bytes: []u8) -> (addr: Address, ok: bool) {
	if len(bytes) != 6 {
		return Address{}, false
	}
	ip := net.IP4_Address{bytes[0], bytes[1], bytes[2], bytes[3]}
	port := (u16(bytes[4]) << 8) | u16(bytes[5])
	addr = Address{ip = ip, port = port}
	return addr, valid_address(addr)
}

// compact_node encodes a contact as 26 bytes: 20-byte id + compact addr.
compact_node :: proc(contact: Contact) -> [26]u8 {
	out: [26]u8
	for i in 0 ..< 20 {
		out[i] = contact.id[i]
	}
	compact := compact_address(contact.addr)
	copy(out[20:26], compact[:])
	return out
}

// parse_compact_node decodes 26 compact bytes; an unusable address fails.
parse_compact_node :: proc(bytes: []u8) -> (contact: Contact, ok: bool) {
	if len(bytes) != 26 {
		return Contact{}, false
	}
	id, id_ok := id_from_bytes(bytes[0:20])
	if !id_ok {
		return Contact{}, false
	}
	addr, addr_ok := parse_compact_address(bytes[20:26])
	if !addr_ok {
		return Contact{}, false
	}
	return Contact{id = id, addr = addr}, true
}

Query_Kind :: enum {
	Ping,
	Find_Node,
	Get_Peers,
	Announce_Peer,
	Unknown,
	Get_Item,
	Put_Item,
	Sample_Infohashes,
}

// Query is one decoded or to-be-encoded KRPC query. token, value and
// salt are owned by a decoded Message and borrowed on encode. The
// BEP 44 fields (value, pubkey, salt, seq, cas, sig) stay zero for
// the classic BEP 5 queries.
Query :: struct {
	kind:         Query_Kind,
	target:       Node_Id,
	hash:         Node_Id,
	port:         u16,
	implied_port: bool,
	token:        []u8,
	want_v4:      bool,
	want_v6:      bool,
	has_want:     bool,
	seq:          i64,
	has_seq:      bool,
	cas:          i64,
	has_cas:      bool,
	value:        []u8,
	pubkey:       [ITEM_PUBKEY_SIZE]u8,
	has_pubkey:   bool,
	salt:         []u8,
	sig:          [ITEM_SIG_SIZE]u8,
	has_sig:      bool,
}

ping_query :: proc() -> Query {
	return Query{kind = .Ping}
}

find_node_query :: proc(target: Node_Id) -> Query {
	return Query{kind = .Find_Node, target = target}
}

get_peers_query :: proc(hash: Node_Id) -> Query {
	return Query{kind = .Get_Peers, hash = hash}
}

announce_peer_query :: proc(hash: Node_Id, port: u16, implied_port: bool, token: []u8) -> Query {
	return Query{kind = .Announce_Peer, hash = hash, port = port, implied_port = implied_port, token = token}
}

// find_node_query_want is find_node_query with an explicit BEP 32 want
// list (has_want is always set, even for an empty list).
find_node_query_want :: proc(target: Node_Id, want_v4: bool, want_v6: bool) -> Query {
	return Query{kind = .Find_Node, target = target, want_v4 = want_v4, want_v6 = want_v6, has_want = true}
}

// get_peers_query_want is get_peers_query with an explicit want list.
get_peers_query_want :: proc(hash: Node_Id, want_v4: bool, want_v6: bool) -> Query {
	return Query{kind = .Get_Peers, hash = hash, want_v4 = want_v4, want_v6 = want_v6, has_want = true}
}

Message_Kind :: enum {
	Query_Message,
	Response_Message,
	Error_Message,
}

// Response_Data and Message live in krpc44.odin (they carry the
// BEP 42/44/51 fields).

clone_bytes :: proc(bytes: []u8, allocator: mem.Allocator) -> []u8 {
	if len(bytes) == 0 {
		return nil
	}
	out := make([]u8, len(bytes), allocator)
	copy(out, bytes)
	return out
}

// message_destroy frees every slice a decoded Message owns.
message_destroy :: proc(msg: ^Message, allocator := context.allocator) {
	if msg == nil {
		return
	}
	if len(msg.tx) > 0 {
		delete(msg.tx, allocator)
	}
	if len(msg.query.token) > 0 {
		delete(msg.query.token, allocator)
	}
	if len(msg.query.value) > 0 {
		delete(msg.query.value, allocator)
	}
	if len(msg.query.salt) > 0 {
		delete(msg.query.salt, allocator)
	}
	if len(msg.response.nodes) > 0 {
		delete(msg.response.nodes, allocator)
	}
	if len(msg.response.peers) > 0 {
		delete(msg.response.peers, allocator)
	}
	if len(msg.response.nodes6) > 0 {
		delete(msg.response.nodes6, allocator)
	}
	if len(msg.response.peers6) > 0 {
		delete(msg.response.peers6, allocator)
	}
	if len(msg.response.token) > 0 {
		delete(msg.response.token, allocator)
	}
	if len(msg.response.value) > 0 {
		delete(msg.response.value, allocator)
	}
	if len(msg.response.samples) > 0 {
		delete(msg.response.samples, allocator)
	}
	if len(msg.error_text) > 0 {
		delete(msg.error_text, allocator)
	}
	msg^ = Message{}
}

// dict_bytes_strict returns the bytes for key and whether it was present;
// ok=false when present with the wrong type (a malformed packet).
dict_bytes_strict :: proc(d: ^bencode.Dict, key: string) -> (value: []u8, present: bool, ok: bool) {
	v := bencode.dict_get(d, key)
	if v == nil {
		return nil, false, true
	}
	bs, is_bytes := bencode.value_as_bytes(v^)
	if !is_bytes {
		return nil, true, false
	}
	return bs, true, true
}

dict_id :: proc(d: ^bencode.Dict, key: string) -> (id: Node_Id, ok: bool) {
	bs, present, strict_ok := dict_bytes_strict(d, key)
	if !present || !strict_ok {
		return Node_Id{}, false
	}
	return id_from_bytes(bs)
}

// parse_want reads a BEP 32 want list. Absent means has_want=false;
// unknown entries are ignored, non-list or non-bytes entries fail.
parse_want :: proc(d: ^bencode.Dict) -> (want_v4: bool, want_v6: bool, has_want: bool, ok: bool) {
	v := bencode.dict_get(d, "want")
	if v == nil {
		return false, false, false, true
	}
	list, is_list := bencode.value_as_list(v^)
	if !is_list {
		return false, false, true, false
	}
	for item in list.items {
		raw, is_bytes := bencode.value_as_bytes(item)
		if !is_bytes {
			return false, false, true, false
		}
		switch transmute(string)raw {
		case "n4":
			want_v4 = true
		case "n6":
			want_v6 = true
		case:
		}
	}
	return want_v4, want_v6, true, true
}

// decode_message parses one KRPC packet (at most MAX_PACKET bytes).
// Returns ok=false for any malformed input; nothing is allocated then.
decode_message :: proc(packet: []u8, allocator := context.allocator) -> (msg: Message, ok: bool) {
	if len(packet) > MAX_PACKET {
		return Message{}, false
	}
	value, derr := bencode.decode(packet, allocator)
	if derr.kind != .None {
		return Message{}, false
	}
	defer bencode.value_destroy(value, allocator)
	dict, is_dict := bencode.value_as_dict(value)
	if !is_dict {
		return Message{}, false
	}
	tx_bytes, tx_present, tx_ok := dict_bytes_strict(&dict, "t")
	if !tx_present || !tx_ok || len(tx_bytes) == 0 || len(tx_bytes) > TX_MAX_SIZE {
		return Message{}, false
	}
	msg.tx = clone_bytes(tx_bytes, allocator)
	decode_top_level_ip(&dict, &msg)
	y_bytes, y_present, y_ok := dict_bytes_strict(&dict, "y")
	if !y_present || !y_ok {
		message_destroy(&msg, allocator)
		return Message{}, false
	}
	y := transmute(string)y_bytes
	switch y {
	case "q":
		if !decode_query_message(&dict, &msg, allocator) {
			message_destroy(&msg, allocator)
			return Message{}, false
		}
	case "r":
		if !decode_response_message(&dict, &msg, allocator) {
			message_destroy(&msg, allocator)
			return Message{}, false
		}
	case "e":
		if !decode_error_message(&dict, &msg, allocator) {
			message_destroy(&msg, allocator)
			return Message{}, false
		}
	case:
		message_destroy(&msg, allocator)
		return Message{}, false
	}
	return msg, true
}

decode_query_message :: proc(dict: ^bencode.Dict, msg: ^Message, allocator: mem.Allocator) -> bool {
	args, has_args := bencode.dict_get_dict(dict, "a")
	if !has_args {
		return false
	}
	sender, sender_ok := dict_id(&args, "id")
	if !sender_ok {
		return false
	}
	msg.kind = .Query_Message
	msg.sender = sender
	ro, has_ro := bencode.dict_get_int(dict, "ro")
	msg.read_only = has_ro && ro == 1
	wv4, wv6, whas, wok := parse_want(&args)
	if !wok {
		return false
	}
	msg.query.want_v4 = wv4
	msg.query.want_v6 = wv6
	msg.query.has_want = whas
	q_bytes, q_present, q_ok := dict_bytes_strict(dict, "q")
	if !q_present || !q_ok {
		msg.query.kind = .Unknown
		return true
	}
	switch transmute(string)q_bytes {
	case "ping":
		msg.query.kind = .Ping
	case "find_node":
		target, target_ok := dict_id(&args, "target")
		if !target_ok {
			return false
		}
		msg.query.kind = .Find_Node
		msg.query.target = target
	case "get_peers":
		hash, hash_ok := dict_id(&args, "info_hash")
		if !hash_ok {
			return false
		}
		msg.query.kind = .Get_Peers
		msg.query.hash = hash
	case "announce_peer":
		return decode_announce_query(&args, msg, allocator)
	case "get":
		return decode_get_query(&args, msg, allocator)
	case "put":
		return decode_put_query(&args, msg, allocator)
	case "sample_infohashes":
		return decode_sample_query(&args, msg, allocator)
	case:
		msg.query.kind = .Unknown
	}
	return true
}

decode_announce_query :: proc(args: ^bencode.Dict, msg: ^Message, allocator: mem.Allocator) -> bool {
	hash, hash_ok := dict_id(args, "info_hash")
	if !hash_ok {
		return false
	}
	implied_raw, has_implied := bencode.dict_get_int(args, "implied_port")
	implied := has_implied && implied_raw != 0
	port: u16 = 0
	if !implied {
		raw_port, has_port := bencode.dict_get_int(args, "port")
		if !has_port || raw_port < 0 || raw_port > i64(max(u16)) {
			return false
		}
		port = u16(raw_port)
	}
	token_bytes, token_present, token_ok := dict_bytes_strict(args, "token")
	if !token_present || !token_ok || len(token_bytes) > TOKEN_MAX_SIZE {
		return false
	}
	msg.query.kind = .Announce_Peer
	msg.query.hash = hash
	msg.query.port = port
	msg.query.implied_port = implied
	msg.query.token = clone_bytes(token_bytes, allocator)
	return true
}

decode_error_message :: proc(dict: ^bencode.Dict, msg: ^Message, allocator: mem.Allocator) -> bool {
	list, has_list := bencode.dict_get_list(dict, "e")
	if !has_list || len(list.items) == 0 {
		return false
	}
	code, is_int := bencode.value_as_int(list.items[0])
	if !is_int {
		return false
	}
	msg.kind = .Error_Message
	msg.error_code = code
	if len(list.items) > 1 {
		if text, is_bytes := bencode.value_as_bytes(list.items[1]); is_bytes {
			msg.error_text = clone_bytes(text, allocator)
		}
	}
	return true
}

decode_response_message :: proc(dict: ^bencode.Dict, msg: ^Message, allocator: mem.Allocator) -> bool {
	args, has_args := bencode.dict_get_dict(dict, "r")
	if !has_args {
		return false
	}
	msg.kind = .Response_Message
	if !decode_response_nodes(&args, msg, allocator) {
		return false
	}
	if !decode_response_values(&args, msg, allocator) {
		return false
	}
	if !decode_response_nodes6(&args, msg, allocator) {
		return false
	}
	if !decode_response_item(&args, msg, allocator) {
		return false
	}
	if !decode_response_sample(&args, msg, allocator) {
		return false
	}
	rwv4, rwv6, rwhas, rwok := parse_want(&args)
	if !rwok {
		return false
	}
	msg.response.want_v4 = rwv4
	msg.response.want_v6 = rwv6
	msg.response.has_want = rwhas
	token_bytes, token_present, token_ok := dict_bytes_strict(&args, "token")
	if !token_ok || (token_present && len(token_bytes) > TOKEN_MAX_SIZE) {
		return false
	}
	msg.response.token = clone_bytes(token_bytes, allocator)
	id, id_ok := dict_id(&args, "id")
	if !id_ok {
		return false
	}
	msg.response.id = id
	msg.sender = id
	return true
}

decode_response_nodes :: proc(args: ^bencode.Dict, msg: ^Message, allocator: mem.Allocator) -> bool {
	raw, present, strict_ok := dict_bytes_strict(args, "nodes")
	if !present {
		return strict_ok
	}
	if !strict_ok || len(raw) % 26 != 0 || len(raw) / 26 > MAX_RESPONSE_NODES {
		return false
	}
	nodes := make([]Contact, len(raw) / 26, allocator)
	count := 0
	for offset := 0; offset < len(raw); offset += 26 {
		contact, contact_ok := parse_compact_node(raw[offset:offset + 26])
		if contact_ok {
			nodes[count] = contact
			count += 1
		}
	}
	if count == 0 {
		delete(nodes, allocator)
		msg.response.nodes = nil
	} else {
		msg.response.nodes = nodes[:count]
	}
	return true
}


// decode_response_nodes6 strict-decodes the BEP 32 nodes6 byte string:
// length a multiple of 38, at most MAX_RESPONSE_NODES6 entries.
decode_response_nodes6 :: proc(args: ^bencode.Dict, msg: ^Message, allocator: mem.Allocator) -> bool {
	raw, present, strict_ok := dict_bytes_strict(args, "nodes6")
	if !present {
		return strict_ok
	}
	if !strict_ok || len(raw) % COMPACT6_NODE_SIZE != 0 || len(raw) / COMPACT6_NODE_SIZE > MAX_RESPONSE_NODES6 {
		return false
	}
	nodes := make([]Contact6, len(raw) / COMPACT6_NODE_SIZE, allocator)
	count := 0
	for offset := 0; offset < len(raw); offset += COMPACT6_NODE_SIZE {
		contact, contact_ok := parse_compact_node6(raw[offset:offset + COMPACT6_NODE_SIZE])
		if contact_ok {
			nodes[count] = contact
			count += 1
		}
	}
	if count == 0 {
		delete(nodes, allocator)
		msg.response.nodes6 = nil
	} else {
		msg.response.nodes6 = nodes[:count]
	}
	return true
}

// decode_response_values strict-decodes the values list: 6-byte IPv4
// peers go to peers, 18-byte IPv6 peers (BEP 32) go to peers6, and
// any other length fails the whole packet.
decode_response_values :: proc(args: ^bencode.Dict, msg: ^Message, allocator: mem.Allocator) -> bool {
	v := bencode.dict_get(args, "values")
	if v == nil {
		return true
	}
	list, is_list := bencode.value_as_list(v^)
	if !is_list || len(list.items) > MAX_RESPONSE_PEERS {
		return false
	}
	peers := make([]Address, len(list.items), allocator)
	peers6 := make([]Address6, len(list.items), allocator)
	defer {
		delete(peers, allocator)
		delete(peers6, allocator)
	}
	count4 := 0
	count6 := 0
	ok := true
	for item in list.items {
		raw, is_bytes := bencode.value_as_bytes(item)
		if !is_bytes {
			ok = false
			break
		}
		if len(raw) == 6 {
			if addr, addr_ok := parse_compact_address(raw); addr_ok {
				peers[count4] = addr
				count4 += 1
			}
		} else if len(raw) == COMPACT6_PEER_SIZE {
			if addr, addr_ok := parse_compact_address6(raw); addr_ok {
				peers6[count6] = addr
				count6 += 1
			}
		} else {
			ok = false
			break
		}
	}
	if !ok {
		return false
	}
	if count4 > 0 {
		msg.response.peers = peers[:count4]
		peers = nil
	}
	if count6 > 0 {
		msg.response.peers6 = peers6[:count6]
		peers6 = nil
	}
	return true
}

encode_outer :: proc(buf: ^[dynamic]u8, entries: []bencode.Dict_Entry, allocator: mem.Allocator) -> (bool, bencode.Error) {
	clear(buf)
	dict := bencode.Dict{entries = entries}
	err := bencode.encode_into(buf, dict, allocator)
	return err.kind == .None, err
}

protocol_version :: proc() -> []u8 {
	return bytes_of("FM\x00\x01")
}

// encode_query writes a `q` packet for query from sender. Returns false
// on allocator failure (buf is then cleared).
encode_query :: proc(buf: ^[dynamic]u8, tx: []u8, sender: Node_Id, query: Query, allocator := context.allocator) -> bool {
	sender_id := sender
	target_id := query.target
	hash_id := query.hash
	args_buf: [6]bencode.Dict_Entry
	args_count := 0
	args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("id"), value = sender_id[:]}
	args_count += 1
	if query.kind == .Announce_Peer {
		args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("implied_port"), value = i64(1 if query.implied_port else 0)}
		args_count += 1
	}
	switch query.kind {
	case .Ping, .Unknown, .Get_Item, .Put_Item, .Sample_Infohashes:
	case .Find_Node:
		args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("target"), value = target_id[:]}
		args_count += 1
	case .Get_Peers:
		args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("info_hash"), value = hash_id[:]}
		args_count += 1
	case .Announce_Peer:
		args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("info_hash"), value = hash_id[:]}
		args_count += 1
		args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("port"), value = i64(query.port)}
		args_count += 1
		args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("token"), value = query.token}
		args_count += 1
	}
	if query.has_want {
		want_items: [2]bencode.Value
		want_count := 0
		if query.want_v4 {
			want_items[want_count] = bytes_of("n4")
			want_count += 1
		}
		if query.want_v6 {
			want_items[want_count] = bytes_of("n6")
			want_count += 1
		}
		args_buf[args_count] = bencode.Dict_Entry{key = bytes_of("want"), value = bencode.List{items = want_items[:want_count]}}
		args_count += 1
	}
	outer_buf: [5]bencode.Dict_Entry
	outer_buf[0] = bencode.Dict_Entry{key = bytes_of("a"), value = bencode.Dict{entries = args_buf[:args_count]}}
	outer_buf[1] = bencode.Dict_Entry{key = bytes_of("q"), value = bytes_of(query_name(query))}
	outer_buf[2] = bencode.Dict_Entry{key = bytes_of("t"), value = tx}
	outer_buf[3] = bencode.Dict_Entry{key = bytes_of("v"), value = protocol_version()}
	outer_buf[4] = bencode.Dict_Entry{key = bytes_of("y"), value = bytes_of("q")}
	ok, _ := encode_outer(buf, outer_buf[:], allocator)
	return ok
}

query_name :: proc "contextless" (query: Query) -> string {
	switch query.kind {
	case .Find_Node:
		return "find_node"
	case .Get_Peers:
		return "get_peers"
	case .Announce_Peer:
		return "announce_peer"
	case .Ping, .Unknown, .Get_Item, .Put_Item, .Sample_Infohashes:
		return "ping"
	}
	return "ping"
}

// encode_response writes an `r` packet. With no peers it carries up to
// MAX_ENCODED_NODES compact nodes; with peers it carries up to
// MAX_ENCODED_PEERS compact values instead (as in the Rust codec).
encode_response :: proc(buf: ^[dynamic]u8, tx: []u8, sender: Node_Id, nodes: []Contact, peers: []Address, token: []u8, has_token: bool, allocator := context.allocator) -> bool {
	sender_id := sender
	raw_peers: [MAX_ENCODED_PEERS][6]u8
	items: [MAX_ENCODED_PEERS]bencode.Value
	r_buf: [3]bencode.Dict_Entry
	r_count := 0
	r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("id"), value = sender_id[:]}
	r_count += 1
	raw_nodes: [MAX_ENCODED_NODES * 26]u8
	raw_used := 0
	if len(peers) == 0 {
		shown := min(len(nodes), MAX_ENCODED_NODES)
		for i in 0 ..< shown {
			compact := compact_node(nodes[i])
			copy(raw_nodes[raw_used:raw_used + 26], compact[:])
			raw_used += 26
		}
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("nodes"), value = raw_nodes[:raw_used]}
		r_count += 1
	}
	if has_token {
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("token"), value = token}
		r_count += 1
	}
	if len(peers) > 0 {
		shown := min(len(peers), MAX_ENCODED_PEERS)
		for i in 0 ..< shown {
			raw_peers[i] = compact_address(peers[i])
			items[i] = raw_peers[i][:]
		}
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("values"), value = bencode.List{items = items[:shown]}}
		r_count += 1
	}
	outer_buf: [4]bencode.Dict_Entry
	outer_buf[0] = bencode.Dict_Entry{key = bytes_of("r"), value = bencode.Dict{entries = r_buf[:r_count]}}
	outer_buf[1] = bencode.Dict_Entry{key = bytes_of("t"), value = tx}
	outer_buf[2] = bencode.Dict_Entry{key = bytes_of("v"), value = protocol_version()}
	outer_buf[3] = bencode.Dict_Entry{key = bytes_of("y"), value = bytes_of("r")}
	ok, _ := encode_outer(buf, outer_buf[:], allocator)
	return ok
}

// encode_response_ex writes an `r` packet with optional IPv6 data:
// nodes6 (38-byte contacts) when nodes6 is non-empty, 18-byte IPv6
// peers appended to values alongside IPv4 peers (50 total), and a
// want echo when has_want. With no peers it carries nodes like
// encode_response; with peers it carries values instead.
encode_response_ex :: proc(buf: ^[dynamic]u8, tx: []u8, sender: Node_Id, nodes: []Contact, nodes6: []Contact6, peers: []Address, peers6: []Address6, token: []u8, has_token: bool, want_v4: bool, want_v6: bool, has_want: bool, allocator := context.allocator) -> bool {
	sender_id := sender
	raw_peers: [MAX_ENCODED_PEERS][6]u8
	raw_peers6: [MAX_ENCODED_PEERS][COMPACT6_PEER_SIZE]u8
	items: [MAX_ENCODED_PEERS]bencode.Value
	r_buf: [6]bencode.Dict_Entry
	r_count := 0
	r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("id"), value = sender_id[:]}
	r_count += 1
	has_peers := len(peers) > 0 || len(peers6) > 0
	if !has_peers {
		raw_nodes: [MAX_ENCODED_NODES * 26]u8
		raw_used := 0
		shown := min(len(nodes), MAX_ENCODED_NODES)
		for i in 0 ..< shown {
			compact := compact_node(nodes[i])
			copy(raw_nodes[raw_used:raw_used + 26], compact[:])
			raw_used += 26
		}
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("nodes"), value = raw_nodes[:raw_used]}
		r_count += 1
	}
	if len(nodes6) > 0 && !has_peers {
		raw_nodes6: [MAX_ENCODED_NODES6 * COMPACT6_NODE_SIZE]u8
		raw6_used := 0
		shown6 := min(len(nodes6), MAX_ENCODED_NODES6)
		for i in 0 ..< shown6 {
			compact6 := compact_node6(nodes6[i])
			copy(raw_nodes6[raw6_used:raw6_used + COMPACT6_NODE_SIZE], compact6[:])
			raw6_used += COMPACT6_NODE_SIZE
		}
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("nodes6"), value = raw_nodes6[:raw6_used]}
		r_count += 1
	}
	if has_token {
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("token"), value = token}
		r_count += 1
	}
	if has_peers {
		shown := 0
		for i in 0 ..< min(len(peers), MAX_ENCODED_PEERS) {
			raw_peers[shown] = compact_address(peers[i])
			items[shown] = raw_peers[shown][:]
			shown += 1
		}
		for i in 0 ..< min(len(peers6), MAX_ENCODED_PEERS) {
				if shown >= MAX_ENCODED_PEERS {
				break
			}
			raw_peers6[i] = compact_address6(peers6[i])
			items[shown] = raw_peers6[i][:]
			shown += 1
		}
		r_buf[r_count] = bencode.Dict_Entry{key = bytes_of("values"), value = bencode.List{items = items[:shown]}}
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
	outer_buf: [4]bencode.Dict_Entry
	outer_buf[0] = bencode.Dict_Entry{key = bytes_of("r"), value = bencode.Dict{entries = r_buf[:r_count]}}
	outer_buf[1] = bencode.Dict_Entry{key = bytes_of("t"), value = tx}
	outer_buf[2] = bencode.Dict_Entry{key = bytes_of("v"), value = protocol_version()}
	outer_buf[3] = bencode.Dict_Entry{key = bytes_of("y"), value = bytes_of("r")}
	ok, _ := encode_outer(buf, outer_buf[:], allocator)
	return ok
}
// encode_error writes an `e` packet: e=[code, text].
encode_error :: proc(buf: ^[dynamic]u8, tx: []u8, code: i64, text: string, allocator := context.allocator) -> bool {
	items: [2]bencode.Value
	items[0] = code
	items[1] = bytes_of(text)
	outer_buf: [3]bencode.Dict_Entry
	outer_buf[0] = bencode.Dict_Entry{key = bytes_of("e"), value = bencode.List{items = items[:]}}
	outer_buf[1] = bencode.Dict_Entry{key = bytes_of("t"), value = tx}
	outer_buf[2] = bencode.Dict_Entry{key = bytes_of("y"), value = bytes_of("e")}
	ok, _ := encode_outer(buf, outer_buf[:], allocator)
	return ok
}

// ids_equal compares two node ids (the [20]u8 alias compares with ==).
ids_equal :: proc(a, b: Node_Id) -> bool {
	return a == b
}