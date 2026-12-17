package dht

import "core:testing"
import "core:time"

hex_nibble :: proc(c: u8) -> u8 {
	switch {
	case c >= '0' && c <= '9':
		return c - '0'
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10
	}
	return 0
}

hex_to_id :: proc(t: ^testing.T, text: string) -> Node_Id {
	id: Node_Id
	if !testing.expect_value(t, len(text), 40) {
		return id
	}
	b := transmute([]u8)text
	for i in 0 ..< 20 {
		id[i] = (hex_nibble(b[2 * i]) << 4) | hex_nibble(b[2 * i + 1])
	}
	return id
}

hex_to_arr :: proc(t: ^testing.T, text: string, n: int) -> []u8 {
	out := make([]u8, n, context.allocator)
	if !testing.expect_value(t, len(text), n * 2) {
		return out
	}
	b := transmute([]u8)text
	for i in 0 ..< n {
		out[i] = (hex_nibble(b[2 * i]) << 4) | hex_nibble(b[2 * i + 1])
	}
	return out
}

bep44_seed_bytes :: proc(t: ^testing.T) -> []u8 {
	return hex_to_arr(t, "e06d3183d14159228433ed599221b80bd0a5ce8352e4bdf0262f76786ef1c74d", 32)
}

@(test)
test_bep44_vector_mutable :: proc(t: ^testing.T) {
	value := bytes_of("12:Hello World!")
	// The BEP publishes the expanded private key; verification uses
	// the published public key and signature directly.
	pub_bytes := hex_to_arr(t, "77ff84905a91936367c01360803104f92432fcd904a43511876df5cdf3e7e548", 32)
	defer delete(pub_bytes)
	pubkey: [32]u8
	copy(pubkey[:], pub_bytes)
	sig_bytes := hex_to_arr(t, "305ac8aeb6c9c151fa120f120ea2cfb923564e11552d06a5d856091e5e853cff1260d3f39e4999684aa92eb73ffd136e6f4f3ecbfda0ce53a1608ecd7ae21f01", 64)
	defer delete(sig_bytes)
	sig: [64]u8
	copy(sig[:], sig_bytes)
	target, target_ok := item_target_mutable(pubkey, nil)
	if testing.expect(t, target_ok, "target failed") {
		exp := hex_to_id(t, "4a533d47ec9c7d95b1ad75f576cffc641853b750")
		testing.expect_value(t, target, exp)
	}
	testing.expect(t, mutable_item_verify(pubkey, sig, nil, 1, value), "BEP vector verify failed")
	testing.expect(t, !mutable_item_verify(pubkey, sig, nil, 2, value), "wrong seq verified")
	testing.expect(t, !mutable_item_verify(pubkey, sig, bytes_of("x"), 1, value), "wrong salt verified")
	// Seed-based sign/verify round-trip through the same buffer rules.
	seed := bep44_seed_bytes(t)
	defer delete(seed)
	round_pub, _ := mutable_item_pubkey(seed)
	round_sig, sign_ok := mutable_item_sign(seed, nil, 1, value)
	if testing.expect(t, sign_ok, "sign failed") {
		testing.expect(t, mutable_item_verify(round_pub, round_sig, nil, 1, value), "round-trip verify failed")
		testing.expect(t, !mutable_item_verify(round_pub, round_sig, nil, 1, bytes_of("12:Hello World?")), "tampered value verified")
	}
}

@(test)
test_bep44_vector_mutable_salt :: proc(t: ^testing.T) {
	value := bytes_of("12:Hello World!")
	salt := bytes_of("foobar")
	pub_bytes := hex_to_arr(t, "77ff84905a91936367c01360803104f92432fcd904a43511876df5cdf3e7e548", 32)
	defer delete(pub_bytes)
	pubkey: [32]u8
	copy(pubkey[:], pub_bytes)
	sig_bytes := hex_to_arr(t, "6834284b6b24c3204eb2fea824d82f88883a3d95e8b4a21b8c0ded553d17d17ddf9a8a7104b1258f30bed3787e6cb896fca78c58f8e03b5f18f14951a87d9a08", 64)
	defer delete(sig_bytes)
	sig: [64]u8
	copy(sig[:], sig_bytes)
	target, target_ok := item_target_mutable(pubkey, salt)
	if testing.expect(t, target_ok, "target failed") {
		exp := hex_to_id(t, "411eba73b6f087ca51a3795d9c8c938d365e32c1")
		testing.expect_value(t, target, exp)
	}
	testing.expect(t, mutable_item_verify(pubkey, sig, salt, 1, value), "BEP salted vector verify failed")
	testing.expect(t, !mutable_item_verify(pubkey, sig, nil, 1, value), "unsalted verify of salted sig passed")
}

@(test)
test_bep44_vector_immutable_and_caps :: proc(t: ^testing.T) {
	value := bytes_of("12:Hello World!")
	target, ok := item_target_immutable(value)
	if testing.expect(t, ok, "immutable target failed") {
		exp := hex_to_id(t, "e5f96f6f38320f0f33959cb4d3d656452117aadb")
		testing.expect_value(t, target, exp)
	}
	big := make([]u8, ITEM_VALUE_MAX + 1, context.allocator)
	defer delete(big)
	for i in 0 ..< len(big) { big[i] = 'a' }
	_, big_ok := item_target_immutable(big)
	testing.expect(t, !big_ok, "oversize immutable target accepted")
	seed := bep44_seed_bytes(t)
	defer delete(seed)
	_, sign_ok := mutable_item_sign(seed, nil, 1, big)
	testing.expect(t, !sign_ok, "oversize sign accepted")
	long_salt := make([]u8, ITEM_SALT_MAX + 1, context.allocator)
	defer delete(long_salt)
	for i in 0 ..< len(long_salt) { long_salt[i] = 's' }
	pubkey: [32]u8
	_, salt_ok := item_target_mutable(pubkey, long_salt)
	testing.expect(t, !salt_ok, "oversize salt accepted")
}

make_mutable_item :: proc(t: ^testing.T, seed: []u8, salt: []u8, seq: i64, value: []u8) -> Stored_Item {
	pubkey, pub_ok := mutable_item_pubkey(seed)
	if !testing.expect(t, pub_ok, "pubkey failed") { return Stored_Item{} }
	sig, sig_ok := mutable_item_sign(seed, salt, seq, value)
	if !testing.expect(t, sig_ok, "sign failed") { return Stored_Item{} }
	target, _ := item_target_mutable(pubkey, salt)
	item := Stored_Item{target = target, mutable = true, pubkey = pubkey, seq = seq, sig = sig}
	item.value = clone_bytes(value, context.allocator)
	item.salt = clone_bytes(salt, context.allocator)
	return item
}

@(test)
test_item_store_seq_and_cas_rules :: proc(t: ^testing.T) {
	store: Item_Store
	defer item_store_destroy(&store)
	if !testing.expect(t, item_store_init(&store), "store init failed") { return }
	now := at_secs(0)
	seed := bep44_seed_bytes(t)
	defer delete(seed)
	v1 := bytes_of("12:Hello World!")
	v2 := bytes_of("12:Hello World?")
	item4 := make_mutable_item(t, seed, nil, 4, v1)
	testing.expect_value(t, item_store_put(&store, item4, item4.target, false, 0, now), Item_Put_Result.Stored)
	item_destroy(&item4)
	stale := make_mutable_item(t, seed, nil, 3, v1)
	testing.expect_value(t, item_store_put(&store, stale, stale.target, false, 0, now), Item_Put_Result.Seq_Stale)
	item_destroy(&stale)
	same := make_mutable_item(t, seed, nil, 4, v1)
	testing.expect_value(t, item_store_put(&store, same, same.target, false, 0, now), Item_Put_Result.Stored)
	item_destroy(&same)
	diff4 := make_mutable_item(t, seed, nil, 4, v2)
	testing.expect_value(t, item_store_put(&store, diff4, diff4.target, false, 0, now), Item_Put_Result.Seq_Stale)
	item_destroy(&diff4)
	item5 := make_mutable_item(t, seed, nil, 5, v2)
	target5 := item5.target
	testing.expect_value(t, item_store_put(&store, item5, target5, true, 4, now), Item_Put_Result.Stored)
	item_destroy(&item5)
	item6 := make_mutable_item(t, seed, nil, 6, v1)
	testing.expect_value(t, item_store_put(&store, item6, item6.target, true, 4, now), Item_Put_Result.Cas_Mismatch)
	item_destroy(&item6)
	tampered := make_mutable_item(t, seed, nil, 9, v1)
	tampered.sig[0] ~= 1
	testing.expect_value(t, item_store_put(&store, tampered, tampered.target, false, 0, now), Item_Put_Result.Bad_Signature)
	item_destroy(&tampered)
	out: Stored_Item
	if testing.expect(t, item_store_get(&store, target5, now, &out), "get failed") {
		defer item_destroy(&out)
		testing.expect_value(t, out.seq, i64(5))
		testing.expect(t, slice_bytes_equal(out.value, v2), "stored value wrong")
	}
}

@(test)
test_item_store_expiry_and_lru :: proc(t: ^testing.T) {
	store: Item_Store
	defer item_store_destroy(&store)
	if !testing.expect(t, item_store_init(&store), "store init failed") { return }
	now := at_secs(0)
	first := bytes_of("i42e")
	target, _ := item_target_immutable(first)
	item := Stored_Item{target = target, value = first}
	testing.expect_value(t, item_store_put(&store, item, target, false, 0, now), Item_Put_Result.Stored)
	out: Stored_Item
	expired := item_store_get(&store, target, time.tick_add(now, 3 * time.Hour), &out)
	testing.expect(t, !expired, "expired item returned")
	for i in 0 ..< ITEM_STORE_MAX {
		val := int_value_bytes(i)
		tg, _ := item_target_immutable(val)
		entry := Stored_Item{target = tg, value = val}
		item_store_put(&store, entry, tg, false, 0, now)
		delete(val)
	}
	testing.expect_value(t, item_store_count(&store), ITEM_STORE_MAX)
	extra_val := int_value_bytes(9999)
	defer delete(extra_val)
	extra_target, _ := item_target_immutable(extra_val)
	extra := Stored_Item{target = extra_target, value = extra_val}
	testing.expect_value(t, item_store_put(&store, extra, extra_target, false, 0, now), Item_Put_Result.Stored)
	testing.expect_value(t, item_store_count(&store), ITEM_STORE_MAX)
	old_val := int_value_bytes(0)
	defer delete(old_val)
	old_target, _ := item_target_immutable(old_val)
	none: Stored_Item
	testing.expect(t, !item_store_get(&store, old_target, now, &none), "LRU oldest not evicted")
}

int_value_bytes :: proc(n: int) -> []u8 {
	digits: [12]u8
	text := format_i64_into(digits[:], i64(n))
	out := make([]u8, 2 + len(text), context.allocator)
	out[0] = 'i'
	copy(out[1:1 + len(text)], transmute([]u8)text)
	out[1 + len(text)] = 'e'
	return out
}
