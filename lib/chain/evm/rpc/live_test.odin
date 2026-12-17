package evm_rpc

import "core:testing"

// Optional live check: run with -define:EVM_RPC_URL=http://127.0.0.1:8545
// (or another endpoint). Skipped when the define is empty.
EVM_RPC_URL :: #config(EVM_RPC_URL, "")

@(test)
test_live_chain_id :: proc(t: ^testing.T) {
	if EVM_RPC_URL == "" {
		return
	}
	ht := http_transport_init(EVM_RPC_URL)
	c := client_init(ht)
	defer client_destroy(&c)
	id, err := chain_id(&c)
	if err != nil {
		testing.expect(t, false, "live chain_id failed")
		return
	}
	testing.expect(t, id > 0)
	bn, berr := block_number(&c)
	if berr != nil {
		testing.expect(t, false, "live block_number failed")
		return
	}
	testing.expect(t, bn >= 0)
}
