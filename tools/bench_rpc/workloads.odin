// Timing and separate Tracking_Allocator passes for the balance baseline.
// Resets keep request ids matched to the fixed response table. Most occur
// inside timed rows; complete-only batch registration is outside the timed
// block. These resets are synthetic benchmark-only bookkeeping (not real
// session id behaviour) and exclude async_cancel. Every timing and allocation
// row asserts its accumulated sink against expected values outside the
// measured pass.
package bench_rpc

import "core:mem"
import "core:time"
import types "onaz:chain/evm/types"
import rpc "onaz:chain/evm/rpc"

FULL_ITERS :: 200_000
ONESHOT_ITERS :: 100_000
BEGIN_ITERS :: 500_000
DECODE_ITERS :: 300_000

COMPLETE_BATCH :: 64
COMPLETE_BATCHES :: 5_000
BATCH16 :: 16
BATCH16_BATCHES :: 10_000

GLOBAL_WARMUP :: 100_000
WARMUP_FULL :: 1_000
WARMUP_SMALL :: 5_000
WARMUP_BATCH :: 4

ALLOC_ITERS :: 1_000
ALLOC_COMPLETE_BATCH :: 50
ALLOC_COMPLETE_BATCHES :: 20

@(private)
expected_word_sink :: proc(total_ops: int) -> u64 {
	return u64(total_ops) * word_sink(0, types.u256_from_u64(EXPECTED_BALANCE_WEI))
}

@(private)
assert_sink :: proc(got, want: u64) {
	assert(got == want, "bench_rpc: accumulated sink mismatch")
}

@(private)
finish_timing :: proc(
	id: Workload_Id,
	label: string,
	iters: int,
	fixture_checksum: u64,
	sink: u64,
	wall_s: f64,
	cpu_s: f64,
	cpu_ok: bool,
) -> Timing_Result {
	cpu_ns := 0.0
	if cpu_ok {
		cpu_ns = cpu_s * 1.0e9 / f64(iters)
	}
	return Timing_Result{
		id         = id,
		label      = label,
		iters      = iters,
		wall_ns_op       = wall_s * 1.0e9 / f64(iters),
		cpu_ns_op        = cpu_ns,
		has_cpu          = cpu_ok,
		fixture_checksum = fixture_checksum,
		sink             = sink,
	}
}

@(private)
finish_alloc :: proc(
	id: Workload_Id,
	label: string,
	track: ^mem.Tracking_Allocator,
	iters: int,
	sink: u64,
) -> Alloc_Result {
	return Alloc_Result{
		id         = id,
		label      = label,
		iters      = iters,
		allocs     = track.total_allocation_count,
		bytes      = track.total_memory_allocated,
		peak_bytes = track.peak_memory_allocated,
		remaining  = track.current_memory_allocated,
		leaked     = len(track.allocation_map),
		bad_frees  = len(track.bad_free_array),
		sink       = sink,
	}
}

@(private)
full_round_trip_once :: proc(s: ^rpc.Async_Session, params: ^Balance_Params, sink: ^u64) {
	s.next_id = 1
	id, req, berr := rpc.async_begin_builder(s, "eth_getBalance", params, balance_params)
	assert(berr == nil, "begin_builder failed")
	delete(req, context.allocator)
	raw, cerr := rpc.async_complete(s, id, BALANCE_RESPONSE)
	assert(cerr == nil, "async_complete failed")
	balance, derr := decode_result_u256_public(raw)
	assert(derr == nil, "typed decode failed")
	delete(raw, context.allocator)
	rpc.error_destroy(&derr)
	sink^ = word_sink(sink^, balance)
}

// warmup_all touches the whole path before any row is timed so later rows
// do not benefit from wasm tier-up or cold caches over the first row.
@(private)
warmup_all :: proc() {
	s, serr := rpc.async_session_init(16)
	assert(serr == nil)
	defer rpc.async_session_destroy(&s)
	params := BALANCE_PARAMS
	sink: u64
	for _ in 0 ..< GLOBAL_WARMUP {
		full_round_trip_once(&s, &params, &sink)
	}
	batch16_once(&s, &params, &sink)
}

@(private)
bench_full_round_trip :: proc() -> Timing_Result {
	s, serr := rpc.async_session_init(16)
	assert(serr == nil)
	defer rpc.async_session_destroy(&s)
	params := BALANCE_PARAMS
	sink: u64
	for _ in 0 ..< WARMUP_FULL {
		full_round_trip_once(&s, &params, &sink)
	}
	wall0 := time.tick_now()
	cpu0, cpu0_ok := self_cpu_seconds()
	for _ in 0 ..< FULL_ITERS {
		full_round_trip_once(&s, &params, &sink)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu1, cpu1_ok := self_cpu_seconds()
	cpu_ok := cpu0_ok && cpu1_ok
	cpu_s := f64(0)
	if cpu_ok {
		cpu_s = cpu1 - cpu0
	}
	assert_sink(sink, expected_word_sink(WARMUP_FULL + FULL_ITERS))
	return finish_timing(
		.Full_Round_Trip, "full_round_trip", FULL_ITERS, FIXTURE_CHECKSUM, sink, wall_s, cpu_s, cpu_ok,
	)
}

@(private)
oneshot_once :: proc(params: ^Balance_Params, sink: ^u64) {
	s, serr := rpc.async_session_init(1)
	assert(serr == nil, "session init failed")
	id, req, berr := rpc.async_begin_builder(&s, "eth_getBalance", params, balance_params)
	assert(berr == nil, "begin_builder failed")
	delete(req, context.allocator)
	raw, cerr := rpc.async_complete(&s, id, BALANCE_RESPONSE)
	assert(cerr == nil, "async_complete failed")
	balance, derr := decode_result_u256_public(raw)
	assert(derr == nil, "typed decode failed")
	delete(raw, context.allocator)
	rpc.error_destroy(&derr)
	rpc.async_session_destroy(&s)
	sink^ = word_sink(sink^, balance)
}

@(private)
bench_round_trip_oneshot :: proc() -> Timing_Result {
	params := BALANCE_PARAMS
	sink: u64
	for _ in 0 ..< WARMUP_FULL {
		oneshot_once(&params, &sink)
	}
	wall0 := time.tick_now()
	cpu0, cpu0_ok := self_cpu_seconds()
	for _ in 0 ..< ONESHOT_ITERS {
		oneshot_once(&params, &sink)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu1, cpu1_ok := self_cpu_seconds()
	cpu_ok := cpu0_ok && cpu1_ok
	cpu_s := f64(0)
	if cpu_ok {
		cpu_s = cpu1 - cpu0
	}
	assert_sink(sink, expected_word_sink(WARMUP_FULL + ONESHOT_ITERS))
	return finish_timing(
		.Round_Trip_OneShot, "round_trip_oneshot", ONESHOT_ITERS, FIXTURE_CHECKSUM, sink, wall_s, cpu_s, cpu_ok,
	)
}

@(private)
begin_builder_once :: proc(s: ^rpc.Async_Session, params: ^Balance_Params, sink: ^u64) {
	s.next_id = 1
	_, req, berr := rpc.async_begin_builder(s, "eth_getBalance", params, balance_params)
	assert(berr == nil, "begin_builder failed")
	sink^ += u64(len(req))
	delete(req, context.allocator)
	// The host dropped the request; clear the pending slot for the next call.
	s.count = 0
}

@(private)
bench_begin_builder :: proc() -> Timing_Result {
	s, serr := rpc.async_session_init(16)
	assert(serr == nil)
	defer rpc.async_session_destroy(&s)
	params := BALANCE_PARAMS
	sink: u64
	for _ in 0 ..< WARMUP_SMALL {
		begin_builder_once(&s, &params, &sink)
	}
	wall0 := time.tick_now()
	cpu0, cpu0_ok := self_cpu_seconds()
	for _ in 0 ..< BEGIN_ITERS {
		begin_builder_once(&s, &params, &sink)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu1, cpu1_ok := self_cpu_seconds()
	cpu_ok := cpu0_ok && cpu1_ok
	cpu_s := f64(0)
	if cpu_ok {
		cpu_s = cpu1 - cpu0
	}
	assert_sink(sink, u64(WARMUP_SMALL + BEGIN_ITERS) * u64(len(EXPECTED_REQUEST)))
	fixture_checksum := fnv1a(FNV_OFFSET, EXPECTED_REQUEST)
	return finish_timing(
		.Begin_Builder, "begin_builder", BEGIN_ITERS, fixture_checksum, sink, wall_s, cpu_s, cpu_ok,
	)
}

@(private)
register_complete_batch :: proc(s: ^rpc.Async_Session, params: ^Balance_Params) {
	s.next_id = 1
	for _ in 0 ..< COMPLETE_BATCH {
		_, req, berr := rpc.async_begin_builder(s, "eth_getBalance", params, balance_params)
		assert(berr == nil, "begin_builder failed")
		delete(req, context.allocator)
	}
	assert(rpc.async_session_len(s) == COMPLETE_BATCH)
}

@(private)
complete_only_batch :: proc(s: ^rpc.Async_Session, sink: ^u64) {
	for j in 0 ..< COMPLETE_BATCH {
		raw, cerr := rpc.async_complete(s, u64(j + 1), BATCH_RESPONSES[j])
		assert(cerr == nil, "async_complete failed")
		sink^ += u64(len(raw))
		delete(raw, context.allocator)
	}
}

@(private)
bench_complete_only :: proc() -> Timing_Result {
	s, serr := rpc.async_session_init(COMPLETE_BATCH)
	assert(serr == nil)
	defer rpc.async_session_destroy(&s)
	params := BALANCE_PARAMS
	sink: u64
	for _ in 0 ..< WARMUP_BATCH {
		register_complete_batch(&s, &params)
		complete_only_batch(&s, &sink)
	}
	wall_total: f64
	cpu_total: f64
	cpu_ok := true
	for _ in 0 ..< COMPLETE_BATCHES {
		register_complete_batch(&s, &params)
		wall0 := time.tick_now()
		cpu0, cpu0_ok := self_cpu_seconds()
		complete_only_batch(&s, &sink)
		wall_total += time.duration_seconds(time.tick_since(wall0))
		cpu1, cpu1_ok := self_cpu_seconds()
		if cpu0_ok && cpu1_ok {
			cpu_total += cpu1 - cpu0
		} else {
			cpu_ok = false
		}
	}
	iters := COMPLETE_BATCHES * COMPLETE_BATCH
	total_ops := WARMUP_BATCH * COMPLETE_BATCH + iters
	assert_sink(sink, u64(total_ops) * u64(len(BALANCE_RESULT_RAW)))
	fixture_checksum := fnv1a(FNV_OFFSET, BALANCE_RESULT_RAW)
	return finish_timing(
		.Complete_Only, "complete_only", iters, fixture_checksum, sink, wall_total, cpu_total, cpu_ok,
	)
}

@(private)
decode_once :: proc(sink: ^u64) {
	balance, derr := decode_result_u256_public(BALANCE_RESULT_RAW)
	assert(derr == nil, "typed decode failed")
	sink^ = word_sink(sink^, balance)
}

@(private)
bench_decode_only :: proc() -> Timing_Result {
	sink: u64
	for _ in 0 ..< WARMUP_SMALL {
		decode_once(&sink)
	}
	wall0 := time.tick_now()
	cpu0, cpu0_ok := self_cpu_seconds()
	for _ in 0 ..< DECODE_ITERS {
		decode_once(&sink)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu1, cpu1_ok := self_cpu_seconds()
	cpu_ok := cpu0_ok && cpu1_ok
	cpu_s := f64(0)
	if cpu_ok {
		cpu_s = cpu1 - cpu0
	}
	assert_sink(sink, expected_word_sink(WARMUP_SMALL + DECODE_ITERS))
	balance, derr := decode_result_u256_public(BALANCE_RESULT_RAW)
	assert(derr == nil)
	be := types.u256_to_be_bytes(balance)
	fixture_checksum := fnv1a(FNV_OFFSET, string(be[:]))
	return finish_timing(
		.Decode_Only, "decode_only", DECODE_ITERS, fixture_checksum, sink, wall_s, cpu_s, cpu_ok,
	)
}

@(private)
batch16_once :: proc(s: ^rpc.Async_Session, params: ^Balance_Params, sink: ^u64) {
	ids: [BATCH16]u64
	s.next_id = 1
	for j in 0 ..< BATCH16 {
		id, req, berr := rpc.async_begin_builder(s, "eth_getBalance", params, balance_params)
		assert(berr == nil, "begin_builder failed")
		delete(req, context.allocator)
		ids[j] = id
	}
	for j in 0 ..< BATCH16 {
		k := BATCH16 - 1 - j
		raw, cerr := rpc.async_complete(s, ids[k], BATCH_RESPONSES[k])
		assert(cerr == nil, "async_complete failed")
		balance, derr := decode_result_u256_public(raw)
		assert(derr == nil, "typed decode failed")
		delete(raw, context.allocator)
		rpc.error_destroy(&derr)
		sink^ = word_sink(sink^, balance)
	}
}

@(private)
bench_batch16_round_trip :: proc() -> Timing_Result {
	s, serr := rpc.async_session_init(BATCH16)
	assert(serr == nil)
	defer rpc.async_session_destroy(&s)
	params := BALANCE_PARAMS
	sink: u64
	for _ in 0 ..< WARMUP_BATCH {
		batch16_once(&s, &params, &sink)
	}
	wall0 := time.tick_now()
	cpu0, cpu0_ok := self_cpu_seconds()
	for _ in 0 ..< BATCH16_BATCHES {
		batch16_once(&s, &params, &sink)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu1, cpu1_ok := self_cpu_seconds()
	cpu_ok := cpu0_ok && cpu1_ok
	cpu_s := f64(0)
	if cpu_ok {
		cpu_s = cpu1 - cpu0
	}
	iters := BATCH16_BATCHES * BATCH16
	assert_sink(sink, expected_word_sink(WARMUP_BATCH * BATCH16 + iters))
	return finish_timing(
		.Batch16_Round_Trip, "batch16_round_trip", iters, FIXTURE_CHECKSUM, sink, wall_s, cpu_s, cpu_ok,
	)
}

@(private)
alloc_full_round_trip :: proc() -> Alloc_Result {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	track_alloc := mem.tracking_allocator(&track)
	mem.tracking_allocator_reset(&track)

	s, serr := rpc.async_session_init(16, context.allocator)
	assert(serr == nil)
	params := BALANCE_PARAMS
	sink: u64
	for _ in 0 ..< ALLOC_ITERS {
		s.next_id = 1
		id, req, berr := rpc.async_begin_builder(
			&s, "eth_getBalance", &params, balance_params, track_alloc,
		)
		assert(berr == nil)
		delete(req, track_alloc)
		raw, cerr := rpc.async_complete(&s, id, BALANCE_RESPONSE, track_alloc)
		assert(cerr == nil)
		balance, derr := decode_result_u256_public(raw, track_alloc)
		assert(derr == nil)
		delete(raw, track_alloc)
		rpc.error_destroy(&derr, track_alloc)
		sink = word_sink(sink, balance)
	}
	rpc.async_session_destroy(&s)
	assert_sink(sink, expected_word_sink(ALLOC_ITERS))
	return finish_alloc(.Full_Round_Trip, "full_round_trip", &track, ALLOC_ITERS, sink)
}

@(private)
alloc_round_trip_oneshot :: proc() -> Alloc_Result {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	track_alloc := mem.tracking_allocator(&track)
	mem.tracking_allocator_reset(&track)

	params := BALANCE_PARAMS
	sink: u64
	for _ in 0 ..< ALLOC_ITERS {
		s, serr := rpc.async_session_init(1, track_alloc)
		assert(serr == nil)
		id, req, berr := rpc.async_begin_builder(
			&s, "eth_getBalance", &params, balance_params, track_alloc,
		)
		assert(berr == nil)
		delete(req, track_alloc)
		raw, cerr := rpc.async_complete(&s, id, BALANCE_RESPONSE, track_alloc)
		assert(cerr == nil)
		balance, derr := decode_result_u256_public(raw, track_alloc)
		assert(derr == nil)
		delete(raw, track_alloc)
		rpc.error_destroy(&derr, track_alloc)
		rpc.async_session_destroy(&s)
		sink = word_sink(sink, balance)
	}
	assert_sink(sink, expected_word_sink(ALLOC_ITERS))
	return finish_alloc(.Round_Trip_OneShot, "round_trip_oneshot", &track, ALLOC_ITERS, sink)
}

@(private)
alloc_begin_builder :: proc() -> Alloc_Result {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	track_alloc := mem.tracking_allocator(&track)
	mem.tracking_allocator_reset(&track)

	s, serr := rpc.async_session_init(16, context.allocator)
	assert(serr == nil)
	params := BALANCE_PARAMS
	sink: u64
	for _ in 0 ..< ALLOC_ITERS {
		s.next_id = 1
		_, req, berr := rpc.async_begin_builder(
			&s, "eth_getBalance", &params, balance_params, track_alloc,
		)
		assert(berr == nil)
		sink += u64(len(req))
		delete(req, track_alloc)
		s.count = 0
	}
	rpc.async_session_destroy(&s)
	assert_sink(sink, u64(ALLOC_ITERS) * u64(len(EXPECTED_REQUEST)))
	return finish_alloc(.Begin_Builder, "begin_builder", &track, ALLOC_ITERS, sink)
}

@(private)
alloc_complete_only :: proc() -> Alloc_Result {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	track_alloc := mem.tracking_allocator(&track)
	mem.tracking_allocator_reset(&track)

	s, serr := rpc.async_session_init(ALLOC_COMPLETE_BATCH, context.allocator)
	assert(serr == nil)
	params := BALANCE_PARAMS
	sink: u64
	for _ in 0 ..< ALLOC_COMPLETE_BATCHES {
		s.next_id = 1
		for _ in 0 ..< ALLOC_COMPLETE_BATCH {
			_, req, berr := rpc.async_begin_builder(
				&s, "eth_getBalance", &params, balance_params, context.allocator,
			)
			assert(berr == nil)
			delete(req, context.allocator)
		}
		for j in 0 ..< ALLOC_COMPLETE_BATCH {
			raw, cerr := rpc.async_complete(&s, u64(j + 1), BATCH_RESPONSES[j], track_alloc)
			assert(cerr == nil)
			sink += u64(len(raw))
			delete(raw, track_alloc)
		}
	}
	rpc.async_session_destroy(&s)
	iters := ALLOC_COMPLETE_BATCHES * ALLOC_COMPLETE_BATCH
	assert_sink(sink, u64(iters) * u64(len(BALANCE_RESULT_RAW)))
	return finish_alloc(.Complete_Only, "complete_only", &track, iters, sink)
}

@(private)
alloc_decode_only :: proc() -> Alloc_Result {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	track_alloc := mem.tracking_allocator(&track)
	mem.tracking_allocator_reset(&track)

	sink: u64
	for _ in 0 ..< ALLOC_ITERS {
		balance, derr := decode_result_u256_public(BALANCE_RESULT_RAW, track_alloc)
		assert(derr == nil)
		sink = word_sink(sink, balance)
	}
	assert_sink(sink, expected_word_sink(ALLOC_ITERS))
	return finish_alloc(.Decode_Only, "decode_only", &track, ALLOC_ITERS, sink)
}
