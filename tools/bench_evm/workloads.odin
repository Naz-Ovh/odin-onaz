// Workload timing and separate Tracking_Allocator passes for tools/bench_evm.
package bench_evm

import "core:mem"
import "core:time"
import types "onaz:chain/evm/types"
import abi "onaz:chain/evm/abi"
import tx "onaz:chain/evm/tx"

ADDRESS_ITERS :: 1_000_000
FORMAT_ITERS :: 1_000_000
KECCAK_ITERS :: 100_000
ABI_ITERS :: 50_000
TX_ITERS :: 20_000
WARMUP_SMALL :: 1_000
WARMUP_ENCODE :: 100
ALLOC_ITERS :: 1_000

@(private)
finish_timing :: proc(
	id: Workload_Id,
	label: string,
	iters: int,
	checksum: u64,
	sink: u64,
	wall_s: f64,
	cpu_s: f64,
) -> Timing_Result {
	cpu_ns := 0.0
	if cpu_s > 0 {
		cpu_ns = cpu_s * 1.0e9 / f64(iters)
	}
	return Timing_Result{
		id         = id,
		label      = label,
		iters      = iters,
		wall_ns_op = wall_s * 1.0e9 / f64(iters),
		cpu_ns_op  = cpu_ns,
		has_cpu    = cpu_s > 0,
		checksum   = checksum,
		sink       = sink,
	}
}

@(private)
address_sink :: proc(sink: u64, addr: types.Address) -> u64 {
	return sink + (u64(addr[0]) | (u64(addr[9]) << 8) | (u64(addr[19]) << 16))
}

@(private)
word_sink :: proc(sink: u64, v: types.U256) -> u64 {
	return sink + (v.limbs[0] + v.limbs[1] + (v.limbs[2] << 1) + (v.limbs[3] << 2))
}

@(private)
hash_sink :: proc(sink: u64, h: types.Hash) -> u64 {
	return sink + (u64(h[0]) | (u64(h[8]) << 8) | (u64(h[16]) << 16) | (u64(h[24]) << 24))
}

@(private)
bytes_sink :: proc(sink: u64, data: []u8) -> u64 {
	n := len(data)
	return sink + (u64(data[0]) | (u64(data[n - 1]) << 8) | (u64(data[n / 2]) << 16) | (u64(n) << 24))
}

@(private)
bench_address_parse_lower :: proc() -> Timing_Result {
	checksum := FNV_OFFSET
	for input in LOWER_POOL {
		addr, err := types.address_from_hex(input)
		assert(err == .None)
		checksum = fnv1a_bytes(checksum, addr[:])
	}
	verify_checksum(.Address_Parse_Lower, checksum)

	sink: u64
	for i in 0 ..< WARMUP_SMALL {
		addr, err := types.address_from_hex(LOWER_POOL[i & 7])
		assert(err == .None)
		sink = address_sink(sink, addr)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< ADDRESS_ITERS {
		addr, err := types.address_from_hex(LOWER_POOL[i & 7])
		assert(err == .None)
		sink = address_sink(sink, addr)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Address_Parse_Lower, "address_from_hex_lower",
		ADDRESS_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
bench_address_parse_checksum :: proc() -> Timing_Result {
	checksum := FNV_OFFSET
	for input in EIP55_VECTORS {
		addr, err := types.address_from_hex(input)
		assert(err == .None)
		checksum = fnv1a_bytes(checksum, addr[:])
	}
	verify_checksum(.Address_Parse_Checksum, checksum)

	sink: u64
	for i in 0 ..< WARMUP_SMALL {
		addr, err := types.address_from_hex(EIP55_VECTORS[i & 7])
		assert(err == .None)
		sink = address_sink(sink, addr)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< ADDRESS_ITERS {
		addr, err := types.address_from_hex(EIP55_VECTORS[i & 7])
		assert(err == .None)
		sink = address_sink(sink, addr)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Address_Parse_Checksum, "address_from_hex_checksum",
		ADDRESS_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
bench_u256_quantity_parse :: proc() -> Timing_Result {
	checksum := FNV_OFFSET
	for input in QUANTITY_INPUTS {
		value, err := types.u256_from_quantity_hex(input)
		assert(err == .None)
		be := types.u256_to_be_bytes(value)
		checksum = fnv1a_bytes(checksum, be[:])
	}
	verify_checksum(.U256_Quantity_Parse, checksum)

	sink: u64
	for i in 0 ..< WARMUP_SMALL {
		value, err := types.u256_from_quantity_hex(QUANTITY_INPUTS[i & 7])
		assert(err == .None)
		sink = word_sink(sink, value)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< ADDRESS_ITERS {
		value, err := types.u256_from_quantity_hex(QUANTITY_INPUTS[i & 7])
		assert(err == .None)
		sink = word_sink(sink, value)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.U256_Quantity_Parse, "u256_from_quantity_hex",
		ADDRESS_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
bench_u256_quantity_format :: proc() -> Timing_Result {
	checksum := FNV_OFFSET
	for value, idx in QUANTITY_VALUES {
		buf: [66]u8
		s, err := types.u256_to_quantity_hex_buf(value, buf[:])
		assert(err == .None && s == QUANTITY_INPUTS[idx])
		checksum = fnv1a_bytes(checksum, transmute([]u8)s)
	}
	verify_checksum(.U256_Quantity_Format, checksum)

	sink: u64
	buf: [66]u8
	for i in 0 ..< WARMUP_SMALL {
		s, err := types.u256_to_quantity_hex_buf(QUANTITY_VALUES[i & 7], buf[:])
		assert(err == .None)
		sink = bytes_sink(sink, transmute([]u8)s)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< FORMAT_ITERS {
		s, err := types.u256_to_quantity_hex_buf(QUANTITY_VALUES[i & 7], buf[:])
		assert(err == .None)
		sink = bytes_sink(sink, transmute([]u8)s)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.U256_Quantity_Format, "u256_to_quantity_hex_buf",
		FORMAT_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
bench_keccak :: proc() -> Timing_Result {
	hash := types.keccak256(KECCAK_FIXTURE[:])
	checksum := fnv1a_bytes(FNV_OFFSET, hash[:])
	verify_checksum(.Keccak256_68B, checksum)

	input := KECCAK_FIXTURE
	sink: u64
	for i in 0 ..< WARMUP_SMALL {
		input[i & 63] = u8(i)
		h := types.keccak256(input[:])
		sink = hash_sink(sink, h)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< KECCAK_ITERS {
		input[i & 63] = u8(i)
		h := types.keccak256(input[:])
		sink = hash_sink(sink, h)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Keccak256_68B, "keccak256_68B",
		KECCAK_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
abi_transfer_fixture :: proc() -> ([2]abi.Abi_Type, [2]abi.Abi_Value) {
	param_types := [2]abi.Abi_Type{
		abi.Type_Address{},
		abi.Type_Uint{bits = 256},
	}
	values := [2]abi.Abi_Value{
		abi.Val_Address{value = ADDRESS_POOL[0]},
		abi.Val_Uint{value = types.u256_from_u64(1000)},
	}
	return param_types, values
}

@(private)
bench_abi_transfer :: proc() -> Timing_Result {
	param_types, values := abi_transfer_fixture()
	fixed, ferr := abi.encode_call(
		TRANSFER_SIGNATURE, param_types[:], values[:], context.allocator,
	)
	assert(ferr == .None && len(fixed) == 68)
	checksum := fnv1a_bytes(FNV_OFFSET, fixed)
	delete(fixed, context.allocator)
	verify_checksum(.Abi_Encode_Transfer, checksum)

	sink: u64
	for i in 0 ..< WARMUP_ENCODE {
		values[0] = abi.Val_Address{value = ADDRESS_POOL[i & 7]}
		values[1] = abi.Val_Uint{value = QUANTITY_VALUES[(i + 3) & 7]}
		out, err := abi.encode_call(
			TRANSFER_SIGNATURE, param_types[:], values[:], context.allocator,
		)
		assert(err == .None && len(out) == 68)
		sink = bytes_sink(sink, out)
		delete(out, context.allocator)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< ABI_ITERS {
		values[0] = abi.Val_Address{value = ADDRESS_POOL[i & 7]}
		values[1] = abi.Val_Uint{value = QUANTITY_VALUES[(i + 3) & 7]}
		out, err := abi.encode_call(
			TRANSFER_SIGNATURE, param_types[:], values[:], context.allocator,
		)
		assert(err == .None && len(out) == 68)
		sink = bytes_sink(sink, out)
		delete(out, context.allocator)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Abi_Encode_Transfer, "abi_encode_transfer",
		ABI_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
bench_tx_encode :: proc() -> Timing_Result {
	raw, err := tx.signed_tx_encode(TX_FIXTURE, context.allocator)
	assert(err == .None && len(raw) > 0 && raw[0] == 0x02)
	checksum := fnv1a_bytes(FNV_OFFSET, raw)
	delete(raw, context.allocator)
	verify_checksum(.Tx_Encode_Eip1559_Signed, checksum)

	sink: u64
	stx := TX_FIXTURE
	for i in 0 ..< WARMUP_ENCODE {
		stx.signature.y_parity = u8(i & 1)
		out, e := tx.signed_tx_encode(stx, context.allocator)
		assert(e == .None && len(out) > 0)
		sink = bytes_sink(sink, out)
		delete(out, context.allocator)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< TX_ITERS {
		stx.signature.y_parity = u8(i & 1)
		out, e := tx.signed_tx_encode(stx, context.allocator)
		assert(e == .None && len(out) > 0)
		sink = bytes_sink(sink, out)
		delete(out, context.allocator)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Tx_Encode_Eip1559_Signed, "signed_tx_encode_eip1559",
		TX_ITERS, checksum, sink, wall_s, cpu_s,
	)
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
alloc_address_parse_lower :: proc() -> Alloc_Result {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	mem.tracking_allocator_reset(&track)

	sink: u64
	for i in 0 ..< ALLOC_ITERS {
		addr, err := types.address_from_hex(LOWER_POOL[i & 7])
		assert(err == .None)
		sink = address_sink(sink, addr)
	}
	context.allocator = old
	return finish_alloc(.Address_Parse_Lower, "address_from_hex_lower", &track, ALLOC_ITERS, sink)
}

@(private)
alloc_address_parse_checksum :: proc() -> Alloc_Result {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	mem.tracking_allocator_reset(&track)

	sink: u64
	for i in 0 ..< ALLOC_ITERS {
		addr, err := types.address_from_hex(EIP55_VECTORS[i & 7])
		assert(err == .None)
		sink = address_sink(sink, addr)
	}
	context.allocator = old
	return finish_alloc(
		.Address_Parse_Checksum, "address_from_hex_checksum", &track, ALLOC_ITERS, sink,
	)
}

@(private)
alloc_u256_quantity_parse :: proc() -> Alloc_Result {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	mem.tracking_allocator_reset(&track)

	sink: u64
	for i in 0 ..< ALLOC_ITERS {
		value, err := types.u256_from_quantity_hex(QUANTITY_INPUTS[i & 7])
		assert(err == .None)
		sink = word_sink(sink, value)
	}
	context.allocator = old
	return finish_alloc(
		.U256_Quantity_Parse, "u256_from_quantity_hex", &track, ALLOC_ITERS, sink,
	)
}

@(private)
alloc_u256_quantity_format :: proc() -> Alloc_Result {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	mem.tracking_allocator_reset(&track)

	sink: u64
	buf: [66]u8
	for i in 0 ..< ALLOC_ITERS {
		s, err := types.u256_to_quantity_hex_buf(QUANTITY_VALUES[i & 7], buf[:])
		assert(err == .None)
		sink = bytes_sink(sink, transmute([]u8)s)
	}
	context.allocator = old
	return finish_alloc(
		.U256_Quantity_Format, "u256_to_quantity_hex_buf", &track, ALLOC_ITERS, sink,
	)
}

@(private)
alloc_keccak :: proc() -> Alloc_Result {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	mem.tracking_allocator_reset(&track)

	input := KECCAK_FIXTURE
	sink: u64
	for i in 0 ..< ALLOC_ITERS {
		input[i & 63] = u8(i)
		h := types.keccak256(input[:])
		sink = hash_sink(sink, h)
	}
	context.allocator = old
	return finish_alloc(.Keccak256_68B, "keccak256_68B", &track, ALLOC_ITERS, sink)
}

@(private)
alloc_abi_transfer :: proc() -> Alloc_Result {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	track_alloc := mem.tracking_allocator(&track)
	context.allocator = track_alloc
	mem.tracking_allocator_reset(&track)

	param_types, values := abi_transfer_fixture()
	sink: u64
	for i in 0 ..< ALLOC_ITERS {
		values[0] = abi.Val_Address{value = ADDRESS_POOL[i & 7]}
		values[1] = abi.Val_Uint{value = QUANTITY_VALUES[(i + 3) & 7]}
		out, err := abi.encode_call(
			TRANSFER_SIGNATURE, param_types[:], values[:], track_alloc,
		)
		assert(err == .None && len(out) == 68)
		sink = bytes_sink(sink, out)
		delete(out, track_alloc)
	}
	context.allocator = old
	return finish_alloc(.Abi_Encode_Transfer, "abi_encode_transfer", &track, ALLOC_ITERS, sink)
}

@(private)
alloc_tx_encode :: proc() -> Alloc_Result {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	track_alloc := mem.tracking_allocator(&track)
	context.allocator = track_alloc
	mem.tracking_allocator_reset(&track)

	sink: u64
	stx := TX_FIXTURE
	for i in 0 ..< ALLOC_ITERS {
		stx.signature.y_parity = u8(i & 1)
		out, err := tx.signed_tx_encode(stx, track_alloc)
		assert(err == .None && len(out) > 0)
		sink = bytes_sink(sink, out)
		delete(out, track_alloc)
	}
	context.allocator = old
	return finish_alloc(
		.Tx_Encode_Eip1559_Signed, "signed_tx_encode_eip1559", &track, ALLOC_ITERS, sink,
	)
}
