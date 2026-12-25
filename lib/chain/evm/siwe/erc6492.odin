package siwe

import "base:runtime"
import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// ERC-6492 signature validation for counterfactual (not-yet-deployed)
// contract wallets, plus already-deployed EIP-1271 wallets.
//
// A wrapped signature is:
//   abi.encode(address factory, bytes factoryCalldata, bytes innerSig)
//   || 0x6492649264926492649264926492649264926492649264926492649264926492
// The magic suffix is 0x64, 0x92 repeated 16 times (see
// ERC6492_MAGIC_SUFFIX). Detection always runs before the EIP-1271 code
// check and before EOA ecrecover recovery, per ERC-6492.

// ERC6492_MAGIC_SUFFIX is the 32-byte magic value that marks a wrapped
// counterfactual signature: 0x6492 repeated 16 times.
ERC6492_MAGIC_SUFFIX :: [32]u8{
	0x64, 0x92, 0x64, 0x92, 0x64, 0x92, 0x64, 0x92,
	0x64, 0x92, 0x64, 0x92, 0x64, 0x92, 0x64, 0x92,
	0x64, 0x92, 0x64, 0x92, 0x64, 0x92, 0x64, 0x92,
	0x64, 0x92, 0x64, 0x92, 0x64, 0x92, 0x64, 0x92,
}

// ERC6492_VALIDATOR_BYTECODE_HEX is the creation bytecode of the
// ERC-6492 reference universal signature validator (UniversalSigValidator
// / ValidateSigOffchain), used for a single deployless eth_call with no
// `to` address.
//
// Source: wevm/viem src/constants/contracts.ts, constant
// `erc6492SignatureValidatorByteCode` (MIT), main commit
// 059cea954c75a129ba24d032759e46f95b5b070f (viem 2.58.13):
// https://raw.githubusercontent.com/wevm/viem/059cea954c75a129ba24d032759e46f95b5b070f/src/constants/contracts.ts
// Cross-checked against AmbireTech/signature-validator 1.5.0 index.ts
// `universalValidator` (MIT), commit 6c57f4a8029521c1b5163f0f79c647a835193398:
// https://raw.githubusercontent.com/AmbireTech/signature-validator/6c57f4a8029521c1b5163f0f79c647a835193398/index.ts
// The two copies differ byte-for-byte (different solc codegen outputs);
// this constant uses viem's copy. See README.md.
ERC6492_VALIDATOR_BYTECODE_HEX :: "0x608060405234801561001057600080fd5b506040516106ad3803806106ad83398101604081905261002f91610537565b600061003c848484610048565b9050806000526001601ff35b60007f649264926492649264926492649264926492649264926492649264926492649261007483610425565b036101e7576000606080848060200190518101906100929190610590565b60405192955090935091506000906001600160a01b038516906100b69085906105f6565b6000604051808303816000865af19150503d80600081146100f3576040519150601f19603f3d011682016040523d82523d6000602084013e6100f8565b606091505b50509050876001600160a01b03163b60000361016057806101605760405162461bcd60e51b815260206004820152601e60248201527f5369676e617475726556616c696461746f723a206465706c6f796d656e74000060448201526064015b60405180910390fd5b604051630b135d3f60e11b808252906001600160a01b038a1690631626ba7e90610190908b908790600401610612565b602060405180830381865afa1580156101ad573d6000803e3d6000fd5b505050506040513d601f19601f820116820180604052508101906101d1919061064c565b6001600160e01b0319161494505050505061041e565b6001600160a01b0384163b1561027a57604051630b135d3f60e11b808252906001600160a01b03861690631626ba7e906102279087908790600401610612565b602060405180830381865afa158015610244573d6000803e3d6000fd5b505050506040513d601f19601f82011682018060405250810190610268919061064c565b6001600160e01b03191614905061041e565b81516041146102df5760405162461bcd60e51b815260206004820152603a602482015260008051602061068d83398151915260448201527f3a20696e76616c6964207369676e6174757265206c656e6774680000000000006064820152608401610157565b6102e761043e565b5060208201516040808401518451859392600091859190811061030c5761030c610676565b016020015160f81c9050601b811480159061032b57508060ff16601c14155b1561038c5760405162461bcd60e51b815260206004820152603b602482015260008051602061068d83398151915260448201527f3a20696e76616c6964207369676e617475726520762076616c756500000000006064820152608401610157565b604080516000808252602082018084528a905260ff841692820192909252606081018590526080810184905260019060a0016020604051602081039080840390855afa1580156103e0573d6000803e3d6000fd5b5050604051601f1901519150506001600160a01b038116158015906104165750886001600160a01b0316816001600160a01b0316145b955050505050505b9392505050565b600060208251101561043657600080fd5b508051015190565b60405180606001604052806003906020820280368337509192915050565b6001600160a01b038116811461047157600080fd5b50565b634e487b7160e01b600052604160045260246000fd5b60005b838110156104a557818101518382015260200161048d565b50506000910152565b600082601f8301126104bf57600080fd5b81516001600160401b038111156104d8576104d8610474565b604051601f8201601f19908116603f011681016001600160401b038111828210171561050657610506610474565b60405281815283820160200185101561051e57600080fd5b61052f82602083016020870161048a565b949350505050565b60008060006060848603121561054c57600080fd5b83516105578161045c565b6020850151604086015191945092506001600160401b0381111561057a57600080fd5b610586868287016104ae565b9150509250925092565b6000806000606084860312156105a557600080fd5b83516105b08161045c565b60208501519093506001600160401b038111156105cc57600080fd5b6105d8868287016104ae565b604086015190935090506001600160401b0381111561057a57600080fd5b6000825161060881846020870161048a565b9190910192915050565b828152604060208201526000825180604084015261063781606085016020870161048a565b601f01601f1916919091016060019392505050565b60006020828403121561065e57600080fd5b81516001600160e01b03198116811461041e57600080fd5b634e487b7160e01b600052603260045260246000fdfe5369676e617475726556616c696461746f72237265636f7665725369676e6572"

ERC6492_VALIDATOR_BYTECODE_LEN :: (len(ERC6492_VALIDATOR_BYTECODE_HEX) - 2) / 2

// is_erc6492_signature reports whether sig ends with the 32-byte
// ERC-6492 magic suffix. It never allocates and accepts any prefix,
// including an empty one (unwrap_erc6492 rejects an empty payload).
@(require_results)
is_erc6492_signature :: proc(sig: []u8) -> bool {
	if len(sig) < len(ERC6492_MAGIC_SUFFIX) {
		return false
	}
	suffix := ERC6492_MAGIC_SUFFIX
	tail := sig[len(sig) - len(suffix):]
	for i in 0 ..< len(suffix) {
		if tail[i] != suffix[i] {
			return false
		}
	}
	return true
}

// unwrap_erc6492 splits a wrapped ERC-6492 signature into its factory
// address, factory calldata and inner ERC-1271/EOA signature. The
// payload is decoded with the strict ABI decoder, so malformed offsets,
// lengths and padding return .Invalid_Signature without panicking.
// calldata and inner_sig are owned by the caller and released with
// delete(..., allocator).
@(require_results)
unwrap_erc6492 :: proc(
	sig: []u8,
	allocator := context.allocator,
) -> (factory: types.Address, calldata: []u8, inner_sig: []u8, err: Error) {
	if !is_erc6492_signature(sig) {
		return {}, nil, nil, .Invalid_Signature
	}
	payload := sig[:len(sig) - len(ERC6492_MAGIC_SUFFIX)]
	r := abi.word_reader_init(payload)
	if nerr := abi.word_reader_need(&r, 3 * abi.WORD_BYTES); nerr != .None {
		return {}, nil, nil, .Invalid_Signature
	}
	addr, aerr := abi.word_reader_address(&r)
	if aerr != .None {
		return {}, nil, nil, .Invalid_Signature
	}
	off1, oerr1 := abi.word_reader_offset(&r, 3 * abi.WORD_BYTES)
	if oerr1 != .None {
		return {}, nil, nil, .Invalid_Signature
	}
	off2, oerr2 := abi.word_reader_offset(&r, 3 * abi.WORD_BYTES)
	if oerr2 != .None {
		return {}, nil, nil, .Invalid_Signature
	}
	tail1 := abi.word_reader_at(payload, off1, off1)
	raw1, b1err := abi.word_reader_bytes(&tail1)
	if b1err != .None {
		return {}, nil, nil, .Invalid_Signature
	}
	tail2 := abi.word_reader_at(payload, off2, off2)
	raw2, b2err := abi.word_reader_bytes(&tail2)
	if b2err != .None {
		return {}, nil, nil, .Invalid_Signature
	}
	var_calldata, c1err := erc6492_clone_bytes(raw1, allocator)
	if c1err != .None {
		return {}, nil, nil, .Alloc_Failed
	}
	calldata = var_calldata
	var_inner_sig, c2err := erc6492_clone_bytes(raw2, allocator)
	if c2err != .None {
		if len(calldata) > 0 {
			delete(calldata, allocator)
		}
		return {}, nil, nil, .Alloc_Failed
	}
	inner_sig = var_inner_sig
	return addr, calldata, inner_sig, .None
}

@(private, require_results)
erc6492_clone_bytes :: proc(src: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	if len(src) == 0 {
		return nil, .None
	}
	out, aerr := make([]u8, len(src), allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	copy(out, src)
	return out, .None
}

// verify_erc6492 verifies a wrapped ERC-6492 signature by calling the
// universal signature validator in a deployless eth_call (no `to`
// address, data = validator creation bytecode || abi.encode(address
// signer, bytes32 hash, bytes signature)). The validator returns 0x01
// for a valid signature; anything else maps to .Invalid_Signature. A
// malformed wrapper is rejected locally before the RPC call.
@(require_results)
verify_erc6492 :: proc(
	c: ^client.Client,
	address: types.Address,
	hash: types.Hash,
	sig: []u8,
	allocator := context.allocator,
) -> Error {
	if c == nil {
		return .Rpc_Error
	}
	_, calldata, inner_sig, uerr := unwrap_erc6492(sig, allocator)
	if uerr != .None {
		return uerr
	}
	if len(calldata) > 0 {
		delete(calldata, allocator)
	}
	if len(inner_sig) > 0 {
		delete(inner_sig, allocator)
	}
	span, serr := abi.word_bytes_span(len(sig))
	if serr != .None {
		return .Invalid_Signature
	}
	params_len, perr := abi.word_add_len(3 * abi.WORD_BYTES, span)
	if perr != .None {
		return .Invalid_Signature
	}
	bytecode_len := ERC6492_VALIDATOR_BYTECODE_LEN
	if params_len > max(int) - bytecode_len {
		return .Invalid_Signature
	}
	data, aerr := make([]u8, bytecode_len + params_len, allocator)
	if aerr != nil {
		return .Alloc_Failed
	}
	defer delete(data, allocator)
	if _, herr := types.hex_decode_buf(ERC6492_VALIDATOR_BYTECODE_HEX[2:], data[:bytecode_len]); herr != .None {
		return .Invalid_Signature
	}
	w, werr := abi.word_writer_init(data[bytecode_len:], params_len)
	if werr != .None {
		return .Invalid_Signature
	}
	h := hash
	abi.word_put_address(&w, address)
	abi.word_put_fixed_bytes(&w, h[:])
	abi.word_put_u64(&w, 96)
	abi.word_put_bytes(&w, sig)
	if _, derr := abi.word_writer_done(&w); derr != .None {
		return .Invalid_Signature
	}
	ret, rerr := rpc.call(
		&c.rpc,
		rpc.Call_Request{data = data},
		rpc.Block_Tag_Name.Latest,
		allocator,
	)
	if rerr != nil {
		err := rerr
		rpc.error_destroy(&err, allocator)
		return .Rpc_Error
	}
	defer if len(ret) > 0 {
		delete(ret, allocator)
	}
	if len(ret) == 1 && ret[0] == 0x01 {
		return .None
	}
	return .Invalid_Signature
}
