package sui_rpc

import "core:testing"

// Optional live check: run with -define:SUI_RPC_URL=https://fullnode.mainnet.sui.io:443
// (or another JSON-RPC endpoint). Skipped when the define is empty.
SUI_RPC_URL :: #config(SUI_RPC_URL, "")

@(test)
test_live_sui_rpc :: proc(t: ^testing.T) {
	if SUI_RPC_URL == "" {
		return
	}
	ht := http_transport_init(SUI_RPC_URL)
	c := client_init(ht)
	defer client_destroy(&c)
	chain_id, err := get_chain_identifier(&c)
	if err != nil {
		error_destroy(&err)
		testing.expect(t, false, "live get_chain_identifier failed")
		return
	}
	testing.expect(t, len(chain_id) > 0)
	delete(chain_id)
	checkpoint, cerr := get_latest_checkpoint_sequence_number(&c)
	if cerr != nil {
		error_destroy(&cerr)
		testing.expect(t, false, "live get_latest_checkpoint_sequence_number failed")
		return
	}
	testing.expect(t, checkpoint >= 0)
}
