package dht

// Client drivers for BEP 44 get/put and BEP 51 sampling. Get runs a
// sequential iterative search (the search6 pattern) over IPv4
// contacts: closest first, referrals folded in, token holders
// collected along the way, 64-query budget, overall deadline.
// Received items are verified (hash and, for mutable items, the
// ed25519 signature) before they are accepted or cached locally.
// Put then writes to the closest token holders (8 max), carrying
// a per-holder cas when that holder returned a mutable value.

import "core:mem"
import "core:time"

ITEM_SEARCH_MAX_KNOWN :: 128
ITEM_SEARCH_MAX_QUERIES :: 64
ITEM_PUT_MAX_TARGETS :: 8
ITEM_MAX_HOLDERS :: 32

Token_Holder4 :: struct {
	contact: Contact,
	token:   []u8,
	has_cas: bool,
	cas:     i64,
}

holders4_destroy :: proc(holders: ^[dynamic]Token_Holder4, allocator: mem.Allocator) {
	if holders == nil {
		return
	}
	for i in 0 ..< len(holders^) {
		if len(holders^[i].token) > 0 {
			delete(holders^[i].token, allocator)
		}
	}
}

holders4_add :: proc(holders: ^[dynamic]Token_Holder4, contact: Contact, token: []u8, has_cas: bool, cas: i64, allocator: mem.Allocator) {
	for i in 0 ..< len(holders^) {
		if holders^[i].contact == contact {
			if has_cas && !holders^[i].has_cas {
				holders^[i].has_cas = true
				holders^[i].cas = cas
			}
			return
		}
	}
	if len(holders^) >= ITEM_MAX_HOLDERS {
		return
	}
	cloned := clone_bytes(token, allocator)
	if _, err := append(holders, Token_Holder4{contact = contact, token = cloned, has_cas = has_cas, cas = cas}); err != nil {
		if len(cloned) > 0 {
			delete(cloned, allocator)
		}
	}
}

// sort_contacts_for_target orders contacts secure-first (BEP 42),
// then by XOR distance to target. Insertion sort, no allocation.
sort_contacts_for_target :: proc(contacts: []Contact, target: Node_Id) {
	for i in 1 ..< len(contacts) {
		key := contacts[i]
		j := i
		for j > 0 && contact4_rank_less(key, contacts[j - 1], target) {
			contacts[j] = contacts[j - 1]
			j -= 1
		}
		contacts[j] = key
	}
}

contact4_rank_less :: proc(a, b: Contact, target: Node_Id) -> bool {
	a_secure := contact_is_secure(a)
	b_secure := contact_is_secure(b)
	if a_secure != b_secure {
		return a_secure
	}
	return contact_less_than(a, b, target)
}

item_search_add :: proc(known: []Contact, queried: []bool, count: ^int, contact: Contact, own: Node_Id) {
	if contact.id == own {
		return
	}
	for i in 0 ..< count^ {
		if known[i].id == contact.id || known[i].addr == contact.addr {
			return
		}
	}
	if count^ >= len(known) {
		return
	}
	known[count^] = contact
	queried[count^] = false
	count^ += 1
}

// item_from_response builds a candidate item from a get response
// and verifies it against target under the caller salt. The result
// is owned by the caller when ok is true.
item_from_response :: proc(resp: Response_Data, target: Node_Id, salt: []u8, allocator: mem.Allocator) -> (item: Stored_Item, ok: bool) {
	if !resp.has_value || len(resp.value) > ITEM_VALUE_MAX {
		return Stored_Item{}, false
	}
	if !value_is_canonical(resp.value, allocator) {
		return Stored_Item{}, false
	}
	candidate := Stored_Item{target = target, value = clone_bytes(resp.value, allocator), mutable = resp.has_pubkey, pubkey = resp.pubkey, seq = resp.seq, sig = resp.sig}
	if resp.has_pubkey {
		candidate.salt = clone_bytes(salt, allocator)
	}
	if !item_verify(candidate, target, salt) {
		item_destroy(&candidate, allocator)
		return Stored_Item{}, false
	}
	return candidate, true
}

// item_search_best folds a verified candidate into the best-so-far:
// immutable keeps the first; mutable keeps the highest seq.
item_search_best :: proc(best: ^Stored_Item, has_best: ^bool, candidate: Stored_Item, allocator: mem.Allocator) {
	cand := candidate
	if !has_best^ {
		best^ = cand
		has_best^ = true
		return
	}
	if cand.mutable && best^.mutable && cand.seq > best^.seq {
		item_destroy(best, allocator)
		best^ = cand
		return
	}
	item_destroy(&cand, allocator)
}

// get_item_search is the shared iterative get behind node_get_item
// and the put drivers. best (owned) is set only when found; holders
// (when non-nil) collects token holders for a following put.
get_item_search :: proc(node: ^Node, target: Node_Id, salt: []u8, seeds: []Contact, timeout: time.Duration, out_item: ^Stored_Item, holders: ^[dynamic]Token_Holder4) -> bool {
	if node == nil || !node.ready || !node.has_socket {
		return false
	}
	known: [ITEM_SEARCH_MAX_KNOWN]Contact
	queried: [ITEM_SEARCH_MAX_KNOWN]bool
	count := 0
	for seed in seeds {
		item_search_add(known[:], queried[:], &count, seed, node.id)
	}
	scratch: [BUCKET_K]Contact
	seed_count := closest_nodes(&node.table, target, time.tick_now(), false, scratch[:])
	for i in 0 ..< seed_count {
		item_search_add(known[:], queried[:], &count, scratch[i], node.id)
	}
	effective_timeout := timeout
	if effective_timeout <= 0 {
		effective_timeout = 4 * node.query_timeout
	}
	deadline := time.tick_add(time.tick_now(), effective_timeout)
	budget := ITEM_SEARCH_MAX_QUERIES
	best: Stored_Item
	has_best := false
	timed_out := false
	for budget > 0 {
		now := time.tick_now()
		if time.tick_diff(now, deadline) <= 0 {
			timed_out = true
			break
		}
		sort_contacts_for_target(known[:count], target)
		index := -1
		for i in 0 ..< count {
			if !queried[i] {
				index = i
				break
			}
		}
		if index < 0 {
			break
		}
		queried[index] = true
		budget -= 1
		contact := known[index]
		remaining := time.tick_diff(time.tick_now(), deadline)
		query_timeout := min(node.query_timeout, remaining)
		resp, okq := rpc_call(node, contact.addr, contact.id, true, get_item_query(target), query_timeout)
		if !okq {
			continue
		}
		holder_cas, holder_has_cas := item_holder_cas(resp)
		if holders != nil && len(resp.token) > 0 {
			holders4_add(holders, contact, resp.token, holder_has_cas, holder_cas, node.allocator)
		}
		if resp.has_value {
			if candidate, cand_ok := item_from_response(resp, target, salt, node.allocator); cand_ok {
				item_search_best(&best, &has_best, candidate, node.allocator)
			}
		}
		for referred in resp.nodes {
			item_search_add(known[:], queried[:], &count, referred, node.id)
		}
		response_data_destroy(&resp, node.allocator)
	}
	_ = timed_out
	if has_best && out_item != nil {
		out_item^ = best
		return true
	}
	if has_best {
		item_destroy(&best, node.allocator)
	}
	return false
}

item_holder_cas :: proc(resp: Response_Data) -> (cas: i64, has_cas: bool) {
	if resp.has_pubkey && resp.has_seq {
		return resp.seq, true
	}
	return 0, false
}

// node_get_item searches for the item at target (empty salt) and
// returns the verified value in out (owned; free with
// item_destroy). True only when a verified item was found. A found
// item is also cached in the local item store.
node_get_item :: proc(node: ^Node, target: Node_Id, seeds: []Contact, timeout: time.Duration, out: ^Stored_Item, allocator := context.allocator) -> bool {
	return node_get_item_ex(node, target, nil, seeds, timeout, out, allocator)
}

// node_get_item_ex is node_get_item for a salted mutable target:
// salt is part of the target derivation and of signature checks.
node_get_item_ex :: proc(node: ^Node, target: Node_Id, salt: []u8, seeds: []Contact, timeout: time.Duration, out: ^Stored_Item, allocator := context.allocator) -> bool {
	if node == nil || out == nil {
		return false
	}
	found := get_item_search(node, target, salt, seeds, timeout, out, nil)
	if found {
		_ = item_store_put(&node.items, out^, target, false, 0, time.tick_now())
		if allocator != node.allocator {
			cached := item_clone(out^, allocator)
			item_destroy(out, node.allocator)
			out^ = cached
		}
	}
	return found
}

sort_holders4 :: proc(holders: []Token_Holder4, target: Node_Id) {
	for i in 1 ..< len(holders) {
		key := holders[i]
		j := i
		for j > 0 && contact4_rank_less(key.contact, holders[j - 1].contact, target) {
			holders[j] = holders[j - 1]
			j -= 1
		}
		holders[j] = key
	}
}

// node_put_immutable stores the encoded value at its SHA-1 key:
// first a get search collects token holders, then the value is
// put to the closest 8. Returns acknowledged puts.
node_put_immutable :: proc(node: ^Node, encoded_value: []u8, seeds: []Contact, timeout: time.Duration) -> (acknowledged: int, ok: bool) {
	target, target_ok := item_target_immutable(encoded_value)
	if !target_ok || node == nil || !node.ready {
		return 0, false
	}
	if !value_is_canonical(encoded_value, node.allocator) {
		return 0, false
	}
	holders := make([dynamic]Token_Holder4, 0, node.allocator)
	defer {
		holders4_destroy(&holders, node.allocator)
		delete(holders)
	}
	existing: Stored_Item
	if get_item_search(node, target, nil, seeds, timeout, &existing, &holders) {
		defer item_destroy(&existing, node.allocator)
	}
	sort_holders4(holders[:], target)
	ack := 0
	for i in 0 ..< min(len(holders), ITEM_PUT_MAX_TARGETS) {
		holder := holders[i]
		resp, sent := rpc_call(node, holder.contact.addr, holder.contact.id, true, put_item_query_immutable(encoded_value, holder.token), node.query_timeout)
		if sent {
			ack += 1
			response_data_destroy(&resp, node.allocator)
		}
	}
	if ack > 0 {
		local := Stored_Item{target = target, value = encoded_value}
		_ = item_store_put(&node.items, local, target, false, 0, time.tick_now())
	}
	return ack, true
}

// node_put_mutable signs and stores a mutable item at seq (the
// 32-byte seed never leaves the caller). Holders that returned a
// previous value get a matching cas. Returns acknowledged puts.
node_put_mutable :: proc(node: ^Node, seed32: []u8, salt: []u8, seq: i64, encoded_value: []u8, seeds: []Contact, timeout: time.Duration) -> (acknowledged: int, ok: bool) {
	if node == nil || !node.ready || seq < 0 {
		return 0, false
	}
	pubkey, pub_ok := mutable_item_pubkey(seed32)
	if !pub_ok {
		return 0, false
	}
	sig, sig_ok := mutable_item_sign(seed32, salt, seq, encoded_value)
	if !sig_ok {
		return 0, false
	}
	target, target_ok := item_target_mutable(pubkey, salt)
	if !target_ok {
		return 0, false
	}
	if !value_is_canonical(encoded_value, node.allocator) {
		return 0, false
	}
	holders := make([dynamic]Token_Holder4, 0, node.allocator)
	defer {
		holders4_destroy(&holders, node.allocator)
		delete(holders)
	}
	existing: Stored_Item
	if get_item_search(node, target, salt, seeds, timeout, &existing, &holders) {
		defer item_destroy(&existing, node.allocator)
	}
	sort_holders4(holders[:], target)
	ack := 0
	for i in 0 ..< min(len(holders), ITEM_PUT_MAX_TARGETS) {
		holder := holders[i]
		query := put_item_query_mutable(encoded_value, holder.token, pubkey, salt, seq, sig, holder.cas, holder.has_cas)
		resp, sent := rpc_call(node, holder.contact.addr, holder.contact.id, true, query, node.query_timeout)
		if sent {
			ack += 1
			response_data_destroy(&resp, node.allocator)
		}
	}
	if ack > 0 {
		local := Stored_Item{target = target, value = encoded_value, mutable = true, pubkey = pubkey, salt = salt, seq = seq, sig = sig}
		_ = item_store_put(&node.items, local, target, false, 0, time.tick_now())
	}
	return ack, true
}

// Sample_Result is one BEP 51 sample_infohashes reply.
Sample_Result :: struct {
	interval: i64,
	num:      i64,
	samples:  []Node_Id,
}

sample_result_destroy :: proc(result: ^Sample_Result, allocator := context.allocator) {
	if result == nil {
		return
	}
	if len(result.samples) > 0 {
		delete(result.samples, allocator)
	}
	result^ = Sample_Result{}
}

// node_sample_infohashes asks one contact for a sample of the
// infohashes it holds peers for. out (owned) is set on success;
// free it with sample_result_destroy.
node_sample_infohashes :: proc(node: ^Node, contact: Contact, target: Node_Id, timeout: time.Duration, out: ^Sample_Result, allocator := context.allocator) -> bool {
	if node == nil || out == nil {
		return false
	}
	resp, ok := rpc_call(node, contact.addr, contact.id, true, sample_infohashes_query(target), timeout)
	if !ok {
		return false
	}
	defer response_data_destroy(&resp, node.allocator)
	if !resp.has_samples {
		return false
	}
	count := len(resp.samples) / NODE_ID_SIZE
	samples := make([]Node_Id, count, allocator)
	for i in 0 ..< count {
		id := samples[i]
		copy(id[:], resp.samples[i * NODE_ID_SIZE:(i + 1) * NODE_ID_SIZE])
		samples[i] = id
	}
	out^ = Sample_Result{interval = resp.interval, num = resp.num, samples = samples}
	return true
}
