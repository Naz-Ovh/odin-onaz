package sol_rpc

import "core:testing"

// Optional live check: run with
// -define:SOLANA_RPC_URL=https://api.devnet.solana.com (or another endpoint).
// Skipped when the define is empty.
SOLANA_RPC_URL :: #config(SOLANA_RPC_URL, "")

@(test)
test_live_solana_rpc :: proc(t: ^testing.T) {
	if SOLANA_RPC_URL == "" {
		return
	}
	ht := http_transport_init(SOLANA_RPC_URL)
	c := client_init(ht)
	defer client_destroy(&c)
	slot, slot_err := get_slot(&c, .Confirmed)
	if slot_err != nil {
		testing.expect(t, false, "live get_slot failed")
		return
	}
	testing.expect(t, slot > 0)
	bh, bh_err := get_latest_blockhash(&c, .Confirmed)
	if bh_err != nil {
		testing.expect(t, false, "live get_latest_blockhash failed")
		return
	}
	testing.expect(t, bh.value.last_valid_block_height > 0)
}
