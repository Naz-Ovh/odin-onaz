package client

import "base:runtime"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// async_read_word_result decodes one exact 32-byte ABI word from a raw JSON
// result string. Plain unescaped results borrow; escaped strings allocate and
// release a temporary with allocator.
@(private, require_results)
async_read_word_result :: proc(
	result: string,
	allocator: runtime.Allocator,
) -> ([32]u8, Error) {
	word: [32]u8
	inner, owned, serr := async_read_json_string(result, allocator)
	if serr != nil {
		return word, serr
	}
	defer if owned {
		delete(inner, allocator)
	}
	if len(inner) < 2 || inner[0] != '0' || (inner[1] != 'x' && inner[1] != 'X') {
		return word, Error(rpc.Decode_Error.Invalid_Hex)
	}
	if _, herr := types.hex_decode_buf(inner[2:], word[:]); herr != .None {
		return word, Error(herr)
	}
	return word, nil
}
