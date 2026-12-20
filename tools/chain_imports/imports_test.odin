package chain_imports

import "core:testing"
import evm_rpc "onaz:chain/evm/rpc"
import sol_rpc "onaz:chain/solana/rpc"
import sui_rpc "onaz:chain/sui/rpc"

// The default name is the last path component. Use distinct local names.
@(test)
test_distinct_rpc_packages :: proc(t: ^testing.T) {
	testing.expect(t, evm_rpc.Client != sol_rpc.Client)
	testing.expect(t, evm_rpc.Client != sui_rpc.Client)
	testing.expect(t, sol_rpc.Client != sui_rpc.Client)
}
