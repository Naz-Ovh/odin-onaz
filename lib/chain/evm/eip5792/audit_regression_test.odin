package eip5792

import "base:runtime"
import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
AR_ORIGIN :: "https://a.example"

@(private)
ar_addr :: proc(hex: string) -> types.Address {
	a, err := types.address_from_hex(hex)
	if err != types.Error.None { panic("bad test address") }
	return a
}

@(test)
test_batch_approval_sha256_collision_proof :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	origin := AR_ORIGIN
	chains := []Wallet_Chain_Config{{chain_id = 1, atomic = .Supported}}
	auths := []Wallet_Authorization{{origin = origin, account = calls_addr(CALLS_ADDR_A)}}
	h: Wallet_Calls_Handler
	testing.expect_value(t, wallet_handler_init(&h, chains, auths, 4, ta), Error.None)
	defer wallet_handler_destroy(&h, ta)
	// The old 64-bit FNV-1a binding collided for these two 8-byte call data
	// payloads under the identical canonical request prefix and suffix.
	data1 := [8]u8{0x0f, 0x72, 0xf7, 0xcb, 0x13, 0xdf, 0xf9, 0x5f}
	data2 := [8]u8{0xc0, 0xa5, 0x20, 0xd6, 0x08, 0xde, 0x10, 0x4f}
	calls1 := [1]Call{{to = calls_addr(CALLS_ADDR_B), data = data1[:]}}
	calls2 := [1]Call{{to = calls_addr(CALLS_ADDR_B), data = data2[:]}}
	req1 := Send_Calls_Params{
		from = calls_addr(CALLS_ADDR_A), chain_id = 1,
		atomic_required = true, calls = calls1[:],
	}
	req2 := req1
	req2.calls = calls2[:]
	fp1, e1 := batch_request_fingerprint(req1, origin, ta)
	fp2, e2 := batch_request_fingerprint(req2, origin, ta)
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, e2, Error.None)
	testing.expect(t, fp1 != fp2)
	approval1, aerr := batch_approval_create(req1, origin, true, ta)
	testing.expect_value(t, aerr, Error.None)
	res, err := handle_send_calls(&h, origin, req2, approval1, ta)
	testing.expect_value(t, err, Error.Invalid_Request)
	testing.expect_value(t, h.batch_count, 0)
	send_calls_result_destroy(&res, ta)
}

@(private)
ar_expect_fp_diff :: proc(
	t: ^testing.T, base_fp: Batch_Fingerprint,
	params: Send_Calls_Params, origin := AR_ORIGIN,
) {
	fp, err := batch_request_fingerprint(params, origin, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, fp != base_fp)
}

@(test)
test_batch_fingerprint_covers_every_field :: proc(t: ^testing.T) {
	ta := context.allocator
	base_cap := [1]Capability{{name = "paymaster", optional = true, payload_json = `{"url":"a"}`}}
	base_call_cap := [1]Capability{{name = "vendor", optional = false}}
	base_calls := [1]Call{{
		to = calls_addr(CALLS_ADDR_B), data = []u8{1, 2}, value = types.u256_from_u64(5),
		capabilities = base_call_cap[:],
	}}
	base := Send_Calls_Params{
		id = "id1", from = calls_addr(CALLS_ADDR_A), chain_id = 1,
		atomic_required = true, calls = base_calls[:], capabilities = base_cap[:],
	}
	base_fp, _ := batch_request_fingerprint(base, AR_ORIGIN, ta)
	ar_expect_fp_diff(t, base_fp, base, "https://b.example")
	no_id := base
	no_id.id = nil
	ar_expect_fp_diff(t, base_fp, no_id)
	change_id := base
	change_id.id = "id2"
	ar_expect_fp_diff(t, base_fp, change_id)
	no_from := base
	no_from.from = nil
	ar_expect_fp_diff(t, base_fp, no_from)
	change_from := base
	change_from.from = calls_addr(CALLS_ADDR_B)
	ar_expect_fp_diff(t, base_fp, change_from)
	change_chain := base
	change_chain.chain_id = 2
	ar_expect_fp_diff(t, base_fp, change_chain)
	change_atomic := base
	change_atomic.atomic_required = false
	ar_expect_fp_diff(t, base_fp, change_atomic)

	c2 := base_calls
	c2[0].to = calls_addr(CALLS_ADDR_A)
	ar_expect_fp_diff(t, base_fp, Send_Calls_Params{
		id = base.id, from = base.from, chain_id = base.chain_id,
		atomic_required = true, calls = c2[:], capabilities = base_cap[:],
	})
	c3 := base_calls
	c3[0].data = nil
	ar_expect_fp_diff(t, base_fp, Send_Calls_Params{
		id = base.id, from = base.from, chain_id = base.chain_id,
		atomic_required = true, calls = c3[:], capabilities = base_cap[:],
	})
	c4 := base_calls
	c4[0].value = types.u256_from_u64(6)
	ar_expect_fp_diff(t, base_fp, Send_Calls_Params{
		id = base.id, from = base.from, chain_id = base.chain_id,
		atomic_required = true, calls = c4[:], capabilities = base_cap[:],
	})
	c5 := base_calls
	c5[0].capabilities = nil
	ar_expect_fp_diff(t, base_fp, Send_Calls_Params{
		id = base.id, from = base.from, chain_id = base.chain_id,
		atomic_required = true, calls = c5[:], capabilities = base_cap[:],
	})
	c6 := base_cap
	c6[0].optional = false
	ar_expect_fp_diff(t, base_fp, Send_Calls_Params{
		id = base.id, from = base.from, chain_id = base.chain_id,
		atomic_required = true, calls = base_calls[:], capabilities = c6[:],
	})
	caps3 := base_cap
	caps3[0].payload_json = `{"url":"b"}`
	ar_expect_fp_diff(t, base_fp, Send_Calls_Params{
		id = base.id, from = base.from, chain_id = base.chain_id,
		atomic_required = true, calls = base_calls[:], capabilities = caps3[:],
	})
	caps4 := base_cap
	caps4[0].name = "other"
	ar_expect_fp_diff(t, base_fp, Send_Calls_Params{
		id = base.id, from = base.from, chain_id = base.chain_id,
		atomic_required = true, calls = base_calls[:], capabilities = caps4[:],
	})
}

@(test)
test_duplicate_origin_id_rejected_across_accounts :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	chains := []Wallet_Chain_Config{{chain_id = 1, atomic = .Supported}}
	auths := []Wallet_Authorization{
		{origin = AR_ORIGIN, account = calls_addr(CALLS_ADDR_A)},
		{origin = AR_ORIGIN, account = calls_addr(CALLS_ADDR_B)},
	}
	h: Wallet_Calls_Handler
	testing.expect_value(t, wallet_handler_init(&h, chains, auths, 4, ta), Error.None)
	defer wallet_handler_destroy(&h, ta)
	calls := [1]Call{{to = calls_addr(CALLS_ADDR_B)}}
	req_a := Send_Calls_Params{
		id = "dup", from = calls_addr(CALLS_ADDR_A), chain_id = 1,
		atomic_required = true, calls = calls[:],
	}
	req_b := req_a
	req_b.from = calls_addr(CALLS_ADDR_B)
	ap_a, e1 := batch_approval_create(req_a, AR_ORIGIN, true, ta)
	ap_b, e2 := batch_approval_create(req_b, AR_ORIGIN, true, ta)
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, e2, Error.None)
	res_a, e3 := handle_send_calls(&h, AR_ORIGIN, req_a, ap_a, ta)
	testing.expect_value(t, e3, Error.None)
	send_calls_result_destroy(&res_a, ta)
	_, e4 := handle_send_calls(&h, AR_ORIGIN, req_b, ap_b, ta)
	testing.expect_value(t, e4, Error.Duplicate_Id)
	testing.expect_value(t, h.batch_count, 1)
	testing.expect_value(t, h.registry.length, 1)
}

@(private)
AR_Alloc_State :: struct {
	backing:  runtime.Allocator,
	max_size: int,
	over:     int,
}

@(private)
ar_alloc_proc :: proc(
	allocator_data: rawptr, mode: runtime.Allocator_Mode,
	size, alignment: int, old_memory: rawptr, old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^AR_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if size > st.max_size { st.max_size = size }
		if size > 1024 * 1024 { st.over += 1; return nil, .Out_Of_Memory }
		return st.backing.procedure(
			st.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return st.backing.procedure(
			st.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
ar_put_u8 :: proc(b: ^[dynamic]u8, v: u8) { append(b, v) }
@(private)
ar_put_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24))
}
@(private)
ar_put_u64 :: proc(b: ^[dynamic]u8, v: u64) {
	for i in 0 ..< 8 { append(b, u8(v >> u64(8 * i))) }
}
@(private)
ar_put_bytes :: proc(b: ^[dynamic]u8, d: []u8) { append(b, ..d) }
@(private)
ar_put_str :: proc(b: ^[dynamic]u8, s: string) {
	ar_put_u32(b, u32(len(s)))
	ar_put_bytes(b, transmute([]u8)s)
}

@(test)
test_import_recovery_rejects_huge_length_before_alloc :: proc(t: ^testing.T) {
	b := [dynamic]u8{}
	defer delete(b)
	ar_put_bytes(&b, transmute([]u8)string(RECOVERY_MAGIC))
	ar_put_u64(&b, 1)
	ar_put_u32(&b, 1)
	ar_put_u32(&b, 0)
	ar_put_u32(&b, 0)
	ar_put_u32(&b, 1)
	ar_put_str(&b, "https://a.example")
	addr := [20]u8{}
	addr[19] = 1
	ar_put_bytes(&b, addr[:])
	ar_put_u64(&b, 1)
	ar_put_str(&b, "b1")
	ar_put_u32(&b, 100)
	ar_put_u8(&b, 0)
	ar_put_u8(&b, 0)
	ar_put_u32(&b, 1)
	ar_put_u64(&b, 0)
	zero32 := [32]u8{}
	ar_put_bytes(&b, zero32[:])
	ar_put_u64(&b, 0)
	ar_put_u64(&b, 0)
	ar_put_bytes(&b, zero32[:])
	ar_put_u32(&b, 1)
	ar_put_bytes(&b, addr[:])
	ar_put_u32(&b, 0)
	ar_put_u32(&b, 0x7fff_ffff)
	state := AR_Alloc_State{backing = context.allocator}
	alloc := runtime.Allocator{procedure = ar_alloc_proc, data = &state}
	h: Wallet_Calls_Handler
	err := import_recovery(&h, b[:], alloc)
	testing.expect_value(t, err, Error.Invalid_Request)
	testing.expect_value(t, state.over, 0)
	testing.expect_value(t, h.batch_count, 0)
}

@(test)
test_import_recovery_rejects_duplicate_origin_id :: proc(t: ^testing.T) {
	b := [dynamic]u8{}
	defer delete(b)
	ar_put_bytes(&b, transmute([]u8)string(RECOVERY_MAGIC))
	ar_put_u64(&b, 1)
	ar_put_u32(&b, 2)
	ar_put_u32(&b, 1)
	ar_put_u64(&b, 1)
	ar_put_u8(&b, u8(Atomic_Capability.Supported))
	ar_put_u8(&b, 0)
	ar_put_u32(&b, 0)
	ar_put_u32(&b, 0)
	ar_put_u32(&b, 2)
	addr_a := calls_addr(CALLS_ADDR_A)
	addr_b := calls_addr(CALLS_ADDR_B)
	ar_put_str(&b, "https://a.example")
	ar_put_bytes(&b, addr_a[:])
	ar_put_u64(&b, 1)
	ar_put_str(&b, "dup")
	ar_put_u32(&b, 100)
	ar_put_u8(&b, 1)
	ar_put_u8(&b, 0)
	ar_put_u32(&b, 0)
	ar_put_str(&b, "https://a.example")
	ar_put_bytes(&b, addr_b[:])
	ar_put_u64(&b, 1)
	ar_put_str(&b, "dup")
	ar_put_u32(&b, 100)
	ar_put_u8(&b, 1)
	ar_put_u8(&b, 0)
	ar_put_u32(&b, 0)
	h: Wallet_Calls_Handler
	err := import_recovery(&h, b[:], context.allocator)
	testing.expect_value(t, err, Error.Duplicate_Id)
	testing.expect_value(t, h.batch_count, 0)
}
