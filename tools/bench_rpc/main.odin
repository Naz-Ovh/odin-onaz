// Release benchmark baseline for one hand-written low-level eth_getBalance
// round trip through rpc.Async_Session, the typed params builder,
// async_complete, a typed U256 decode and cleanup. Native and js_wasm32.
//
// This package uses only public onaz API. rpc.decode_result_u256 is package
// private (lib/chain/evm/rpc/decode_results.odin:215-223), so
// decode_result_u256_public below repeats its exact steps with
// core:encoding/json and rpc.parse_quantity_u256.
package bench_rpc

import "core:fmt"
import "core:strings"
import json "core:encoding/json"
import types "onaz:chain/evm/types"
import rpc "onaz:chain/evm/rpc"

BALANCE_ADDRESS_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
BALANCE_RESULT_RAW :: `"0xde0b6b3a7640000"`
BALANCE_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":"0xde0b6b3a7640000"}`
EXPECTED_REQUEST :: `{"jsonrpc":"2.0","id":1,"method":"eth_getBalance","params":["0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","latest"]}`
EXPECTED_BALANCE_WEI :: u64(1_000_000_000_000_000_000)

FNV_OFFSET :: u64(14695981039346656037)
FNV_PRIME :: u64(1099511628211)

Workload_Id :: enum int {
	Full_Round_Trip,
	Round_Trip_OneShot,
	Begin_Builder,
	Complete_Only,
	Decode_Only,
	Batch16_Round_Trip,
	Logs_1,
	Logs_1000,
	Logs_4000,
	Receipt_Client,
	Block_Client,
	Balance_Client,
}

Num_Workloads :: 12

// Preflight FNV-1a/64 fixture checksums; every run asserts these on both
// targets. Timed and allocation results are checked through each row's sink.
EXPECTED_CHECKSUMS := [Num_Workloads]u64{
	0x46f7d17da20caa7e,
	0x46f7d17da20caa7e,
	0x3831d5fb0c00bd69,
	0x6504a74c2b2229e3,
	0xcab445b446cc2c20,
	0x46f7d17da20caa7e,
	0, 0, 0, 0, 0, 0,
}

Timing_Result :: struct {
	id:         Workload_Id,
	label:      string,
	iters:      int,
	wall_ns_op:       f64,
	cpu_ns_op:        f64,
	has_cpu:          bool,
	fixture_checksum: u64,
	sink:             u64,
}

Alloc_Result :: struct {
	id:         Workload_Id,
	label:      string,
	iters:      int,
	allocs:     i64,
	bytes:      i64,
	peak_bytes: i64,
	remaining:  i64,
	leaked:     int,
	bad_frees:  int,
	sink:       u64,
}

Balance_Params :: struct {
	addr:  types.Address,
	block: rpc.Block_Tag,
}

BALANCE_ADDR: types.Address
BALANCE_PARAMS: Balance_Params
// Responses for ids 1..64. Harness rows reset Async_Session.next_id before
// each fixed-size batch, so a fixed table keeps response bytes identical
// across implementations and avoids per-iteration response formatting.
BATCH_RESPONSES: [64]string
FIXTURE_CHECKSUM: u64

@(private)
fnv1a :: proc(hash: u64, data: string) -> u64 {
	h := hash
	for i in 0 ..< len(data) {
		h ~= u64(data[i])
		h *= FNV_PRIME
	}
	return h
}

@(private)
word_sink :: proc(sink: u64, v: types.U256) -> u64 {
	return sink + (v.limbs[0] + v.limbs[1] + (v.limbs[2] << 1) + (v.limbs[3] << 2))
}

// balance_params writes the typed params of one eth_getBalance request.
@(private)
balance_params :: proc(user: rawptr, b: ^strings.Builder) {
	p := (^Balance_Params)(user)
	rpc.param_address(b, p.addr)
	rpc.param_block_tag(b, p.block)
}

// decode_result_u256_public mirrors the private rpc.decode_result_u256:
// full JSON parse of the raw result member, then strict QUANTITY decode.
@(private, require_results)
decode_result_u256_public :: proc(raw: string, allocator := context.allocator) -> (types.U256, rpc.Error) {
	root, jerr := json.parse_string(raw, json.DEFAULT_SPECIFICATION, true, allocator)
	if jerr != nil {
		return {}, rpc.Decode_Error.Invalid_Json
	}
	defer json.destroy_value(root, allocator)
	switch val in root {
	case json.String:
		return rpc.parse_quantity_u256(string(val))
	case json.Integer:
		if i64(val) < 0 {
			return {}, rpc.Decode_Error.Invalid_Quantity
		}
		return types.u256_from_u64(u64(val)), nil
	case json.Null, json.Float, json.Boolean, json.Array, json.Object:
		return {}, rpc.Decode_Error.Wrong_Type
	}
	return {}, rpc.Decode_Error.Wrong_Type
}

@(private)
verify_checksum :: proc(id: Workload_Id, got: u64) {
	want := EXPECTED_CHECKSUMS[int(id)]
	if want == 0 {
		return
	}
	assert(got == want, "bench_rpc: fixture checksum mismatch")
}

@(private)
init_fixtures :: proc() {
	addr, aerr := types.address_from_hex(BALANCE_ADDRESS_HEX)
	assert(aerr == .None, "bench_rpc: invalid address fixture")
	BALANCE_ADDR = addr
	BALANCE_PARAMS = Balance_Params{addr = addr, block = rpc.Block_Tag_Name.Latest}

	for i in 0 ..< len(BATCH_RESPONSES) {
		BATCH_RESPONSES[i] = fmt.aprintf(
			`{{"jsonrpc":"2.0","id":{},"result":"0xde0b6b3a7640000"}}`,
			u64(i + 1),
			allocator = context.allocator,
		)
	}

	// One full path check, then checksums over the canonical outputs.
	s, serr := rpc.async_session_init(1)
	assert(serr == nil, "bench_rpc: session init failed")
	defer rpc.async_session_destroy(&s)
	id, req, berr := rpc.async_begin_builder(
		&s, "eth_getBalance", &BALANCE_PARAMS, balance_params,
	)
	assert(berr == nil, "bench_rpc: begin_builder failed")
	assert(string(req) == EXPECTED_REQUEST, "bench_rpc: request fixture mismatch")
	raw, cerr := rpc.async_complete(&s, id, BALANCE_RESPONSE)
	assert(cerr == nil, "bench_rpc: complete failed")
	assert(raw == BALANCE_RESULT_RAW, "bench_rpc: result fixture mismatch")
	balance, derr := decode_result_u256_public(raw)
	assert(derr == nil, "bench_rpc: typed decode failed")
	assert(types.u256_eq(balance, types.u256_from_u64(EXPECTED_BALANCE_WEI)))

	be := types.u256_to_be_bytes(balance)
	FIXTURE_CHECKSUM = fnv1a(FNV_OFFSET, string(req))
	FIXTURE_CHECKSUM = fnv1a(FIXTURE_CHECKSUM, raw)
	FIXTURE_CHECKSUM = fnv1a(FIXTURE_CHECKSUM, string(be[:]))

	verify_checksum(.Full_Round_Trip, FIXTURE_CHECKSUM)
	verify_checksum(.Round_Trip_OneShot, FIXTURE_CHECKSUM)
	verify_checksum(.Batch16_Round_Trip, FIXTURE_CHECKSUM)
	verify_checksum(.Begin_Builder, fnv1a(FNV_OFFSET, string(req)))
	verify_checksum(.Complete_Only, fnv1a(FNV_OFFSET, raw))
	verify_checksum(.Decode_Only, fnv1a(FNV_OFFSET, string(be[:])))

	delete(req, context.allocator)
	delete(raw, context.allocator)
}

@(private)
print_timing :: proc(r: Timing_Result) {
	if r.has_cpu {
		fmt.printfln(
			"timing %-24s iters=%-9d wall_ns_op=%-12.3f cpu_ns_op=%-12.3f fixture_checksum=%016x sink=%016x",
			r.label, r.iters, r.wall_ns_op, r.cpu_ns_op, r.fixture_checksum, r.sink,
		)
	} else {
		fmt.printfln(
			"timing %-24s iters=%-9d wall_ns_op=%-12.3f cpu_ns_op=%-12s fixture_checksum=%016x sink=%016x",
			r.label, r.iters, r.wall_ns_op, "n/a", r.fixture_checksum, r.sink,
		)
	}
}

@(private)
print_alloc :: proc(r: Alloc_Result) {
	allocs_op := f64(r.allocs) / f64(r.iters)
	bytes_op := f64(r.bytes) / f64(r.iters)
	fmt.printfln(
		"alloc  %-24s iters=%-9d allocs=%d (%.3f/op) bytes=%d (%.2f/op) peak_bytes=%d remaining=%d leaked=%d bad_frees=%d sink=%016x",
		r.label, r.iters, r.allocs, allocs_op, r.bytes, bytes_op,
		r.peak_bytes, r.remaining, r.leaked, r.bad_frees, r.sink,
	)
}

// Allocation ceilings match the recorded baseline; lower values are allowed.
Alloc_Ceiling :: struct {
	allocs_op:  i64,
	bytes_op:   i64,
	peak_bytes: i64,
}

@(private)
alloc_ceiling :: proc(id: Workload_Id) -> Alloc_Ceiling {
	switch id {
	case .Full_Round_Trip:
		return {6, 341, 230}
	case .Round_Trip_OneShot:
		return {7, 349, 238}
	case .Begin_Builder:
		return {4, 304, 230}
	case .Complete_Only:
		return {1, 19, 19}
	case .Decode_Only:
		return {1, 18, 18}
	case .Batch16_Round_Trip:
		return {}
	case .Logs_1:
		return {20, 6000, 3000}
	case .Logs_1000:
		return {2500, 3000000, 1400000}
	case .Logs_4000:
		return {9000, 12000000, 6000000}
	case .Receipt_Client:
		return {30, 20000, 10000}
	case .Block_Client:
		return {15, 8000, 3000}
	case .Balance_Client:
		return {10, 1500, 500}
	}
	return {}
}

@(private)
check_alloc_clean :: proc(r: Alloc_Result) {
	assert(r.remaining == 0, "bench_rpc: tracked allocation leaked")
	assert(r.leaked == 0, "bench_rpc: tracking map not empty")
	assert(r.bad_frees == 0, "bench_rpc: bad free recorded")
	ceiling := alloc_ceiling(r.id)
	assert(
		r.allocs <= ceiling.allocs_op * i64(r.iters),
		"bench_rpc: allocation count exceeded baseline ceiling",
	)
	assert(
		r.bytes <= ceiling.bytes_op * i64(r.iters),
		"bench_rpc: requested bytes exceeded baseline ceiling",
	)
	assert(
		r.peak_bytes <= ceiling.peak_bytes,
		"bench_rpc: peak tracked bytes exceeded baseline ceiling",
	)
}

@(private)
print_sizes :: proc() {
	fmt.printfln(
		"sizes  Async_Session=%d Client=%d Block_Tag=%d Call_Request=%d U256=%d Address=%d Balance_Params=%d pending_table_16=%d max_response_bytes=%d",
		size_of(rpc.Async_Session),
		size_of(rpc.Client),
		size_of(rpc.Block_Tag),
		size_of(rpc.Call_Request),
		size_of(types.U256),
		size_of(types.Address),
		size_of(Balance_Params),
		rpc.DEFAULT_ASYNC_SESSION_CAPACITY * size_of(u64),
		rpc.DEFAULT_MAX_RESPONSE_BYTES,
	)
}

@(private)
print_memory :: proc(stage: string) {
	n := linear_memory_bytes()
	if n == 0 {
		fmt.printfln("memory %-12s linear_bytes=n/a", stage)
	} else {
		fmt.printfln("memory %-12s linear_bytes=%d", stage, n)
	}
}

main :: proc() {
	init_fixtures()
	init_result_fixtures()

	when ODIN_OS == .JS {
		fmt.println("bench_rpc target=js_wasm32")
	} else {
		fmt.println("bench_rpc target=native")
	}
	fmt.println("fixture eth_getBalance id=1 latest wei=1000000000000000000")
	fmt.println("timing uses public allocator path; alloc line is a separate Tracking_Allocator pass")
	print_sizes()
	print_memory("fixtures")

	warmup_all()

	timings := make([]Timing_Result, Num_Workloads)
	allocs := make([]Alloc_Result, 11)
	defer delete(timings)
	defer delete(allocs)

	timings[0] = bench_full_round_trip()
	timings[1] = bench_round_trip_oneshot()
	timings[2] = bench_begin_builder()
	timings[3] = bench_complete_only()
	timings[4] = bench_decode_only()
	timings[5] = bench_batch16_round_trip()
	timings[6] = bench_logs_1()
	timings[7] = bench_logs_1000()
	timings[8] = bench_logs_4000()
	timings[9] = bench_receipt_client()
	timings[10] = bench_block_client()
	timings[11] = bench_balance_client()

	for r in timings {
		print_timing(r)
	}
	print_memory("timing")

	allocs[0] = alloc_full_round_trip()
	allocs[1] = alloc_round_trip_oneshot()
	allocs[2] = alloc_begin_builder()
	allocs[3] = alloc_complete_only()
	allocs[4] = alloc_decode_only()
	allocs[5] = alloc_logs_1()
	allocs[6] = alloc_logs_1000()
	allocs[7] = alloc_logs_4000()
	allocs[8] = alloc_receipt_client()
	allocs[9] = alloc_block_client()
	allocs[10] = alloc_balance_client()

	for r in allocs {
		check_alloc_clean(r)
		print_alloc(r)
	}
	print_memory("alloc")
	print_memory("end")
}
