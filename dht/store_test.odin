package dht

import "core:testing"

@(test)
test_store_deduplicate_expire_and_bound :: proc(t: ^testing.T) {
	now := at_secs(0)
	store: Peer_Store
	defer peer_store_destroy(&store)
	testing.expect(t, peer_store_init(&store), "store init failed")
	hash: Node_Id
	for i in 0 ..< 20 {
		hash[i] = 1
	}
	for port in 1 ..= 100 {
		peer_store_insert(&store, hash, loopback_address(u16(port)), now)
	}
	testing.expect_value(t, store.count, 64)
	out: [STORE_PEERS_OUT]Address
	testing.expect_value(t, peer_store_peers(&store, hash, now, out[:]), STORE_PEERS_OUT)
	half := at_secs(600)
	peer_store_insert(&store, hash, loopback_address(1), half)
	testing.expect_value(t, peer_store_peers(&store, hash, at_secs(1200), out[:]), 1)
	testing.expect_value(t, peer_store_peers(&store, hash, at_secs(2400), out[:]), 0)
	testing.expect_value(t, store.count, 0)
}