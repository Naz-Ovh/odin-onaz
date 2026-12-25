package eip5792

import "base:runtime"
import "core:crypto"
import "core:crypto/sha2"
import types "onaz:chain/evm/types"

// Batch_Fingerprint is the 256-bit SHA-256 digest binding approval fields.
Batch_Fingerprint :: [32]u8

// Batch_Approval is explicit exact-batch user approval bound to request fields.
Batch_Approval :: struct {
	approved:    bool,
	origin:      string,
	from:        Maybe(types.Address),
	chain_id:    u64,
	call_count:  int,
	fingerprint: Batch_Fingerprint,
}
@(private)
wallet_maybe_addr_equal :: proc(a, b: Maybe(types.Address)) -> bool {
	av, a_ok := a.?
	bv, b_ok := b.?
	if a_ok != b_ok { return false }
	if !a_ok { return true }
	return av == bv
}
@(private)
Approval_Hash :: struct {
	ctx: sha2.Context_256,
}

@(private)
approval_hash_init :: proc() -> Approval_Hash {
	h: Approval_Hash
	sha2.init_256(&h.ctx)
	return h
}

@(private)
approval_hash_u8 :: proc(h: ^Approval_Hash, v: u8) {
	b := [1]u8{v}
	sha2.update(&h.ctx, b[:])
}

@(private)
approval_hash_u64 :: proc(h: ^Approval_Hash, v: u64) {
	b: [8]u8
	for i in 0 ..< 8 { b[i] = u8(v >> u64(56 - 8 * i)) }
	sha2.update(&h.ctx, b[:])
}

@(private)
approval_hash_bytes :: proc(h: ^Approval_Hash, data: []u8) {
	approval_hash_u64(h, u64(len(data)))
	if len(data) > 0 { sha2.update(&h.ctx, data) }
}

@(private)
approval_hash_string :: proc(h: ^Approval_Hash, s: string) {
	approval_hash_bytes(h, transmute([]u8)s)
}

@(private)
approval_hash_address :: proc(h: ^Approval_Hash, addr: types.Address) {
	a := addr
	sha2.update(&h.ctx, a[:])
}

@(private)
approval_hash_capabilities :: proc(h: ^Approval_Hash, caps: []Capability) {
	approval_hash_u64(h, u64(len(caps)))
	for cap in caps {
		approval_hash_string(h, cap.name)
		if cap.optional { approval_hash_u8(h, 1) } else { approval_hash_u8(h, 0) }
		if payload, has := cap.payload_json.?; has {
			approval_hash_u8(h, 1)
			approval_hash_string(h, payload)
		} else {
			approval_hash_u8(h, 0)
		}
	}
}

// batch_request_fingerprint hashes every approval-relevant request field with
// a length-prefixed injective encoding into SHA-256. It allocates nothing.
@(require_results)
batch_request_fingerprint :: proc(
	params: Send_Calls_Params, origin: string, allocator := context.allocator,
) -> (Batch_Fingerprint, Error) {
	_ = allocator
	h := approval_hash_init()
	approval_hash_string(&h, EIP5792_VERSION)
	approval_hash_string(&h, origin)
	if id, has := params.id.?; has {
		approval_hash_u8(&h, 1)
		approval_hash_string(&h, id)
	} else {
		approval_hash_u8(&h, 0)
	}
	if from, has := params.from.?; has {
		approval_hash_u8(&h, 1)
		approval_hash_address(&h, from)
	} else {
		approval_hash_u8(&h, 0)
	}
	approval_hash_u64(&h, params.chain_id)
	if params.atomic_required { approval_hash_u8(&h, 1) } else { approval_hash_u8(&h, 0) }
	approval_hash_u64(&h, u64(len(params.calls)))
	for call in params.calls {
		if to, has := call.to.?; has {
			approval_hash_u8(&h, 1)
			approval_hash_address(&h, to)
		} else {
			approval_hash_u8(&h, 0)
		}
		if data, has := call.data.?; has {
			approval_hash_u8(&h, 1)
			approval_hash_bytes(&h, data)
		} else {
			approval_hash_u8(&h, 0)
		}
		if value, has := call.value.?; has {
			approval_hash_u8(&h, 1)
			be := types.u256_to_be_bytes(value)
			sha2.update(&h.ctx, be[:])
		} else {
			approval_hash_u8(&h, 0)
		}
		approval_hash_capabilities(&h, call.capabilities)
	}
	approval_hash_capabilities(&h, params.capabilities)
	fp: Batch_Fingerprint
	sha2.final(&h.ctx, fp[:])
	return fp, .None
}
// batch_approval_create builds an explicit approval bound to the exact request.
@(require_results)
batch_approval_create :: proc(
	params: Send_Calls_Params, origin: string, approved: bool, allocator := context.allocator,
) -> (Batch_Approval, Error) {
	if len(origin) == 0 || len(origin) > BATCH_REGISTRY_MAX_ORIGIN_BYTES { return {}, .Invalid_Origin }
	fp, err := batch_request_fingerprint(params, origin, allocator)
	if err != .None { return {}, err }
	return Batch_Approval{
		approved = approved, origin = origin, from = params.from,
		chain_id = params.chain_id, call_count = len(params.calls), fingerprint = fp,
	}, .None
}
@(private, require_results)
wallet_verify_approval :: proc(
	params: Send_Calls_Params, origin: string, approval: Batch_Approval, allocator: runtime.Allocator,
) -> Error {
	if !approval.approved { return .User_Rejected }
	if approval.origin != origin || approval.chain_id != params.chain_id ||
		approval.call_count != len(params.calls) ||
		!wallet_maybe_addr_equal(approval.from, params.from) { return .Invalid_Request }
	fp, err := batch_request_fingerprint(params, origin, allocator)
	if err != .None { return err }
	expected := approval.fingerprint
	if crypto.compare_constant_time(fp[:], expected[:]) != 1 {
		return .Invalid_Request
	}
	return .None
}
