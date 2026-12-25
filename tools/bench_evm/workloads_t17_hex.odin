// Bulk hex encode/decode timing and fixtures for tools/bench_evm (T17 R2).
package bench_evm

import "core:time"
import types "onaz:chain/evm/types"

HEX_ENC_32_ITERS :: 200_000
HEX_ENC_256_ITERS :: 50_000
HEX_ENC_4096_ITERS :: 4_000
HEX_ENC_65536_ITERS :: 300
HEX_DEC_32_ITERS :: 200_000
HEX_DEC_256_ITERS :: 50_000
HEX_DEC_4096_ITERS :: 3_000
HEX_DEC_65536_ITERS :: 200

T17_HEX_MAX :: 65_536
T17_HEX_INPUT: [T17_HEX_MAX]u8
T17_HEX_OUT: [2 * T17_HEX_MAX]u8
T17_HEX_ENCODED: [2 * T17_HEX_MAX]u8
T17_HEX_DEC: [T17_HEX_MAX]u8

@(private)
init_t17_hex_fixtures :: proc() {
	for i in 0 ..< T17_HEX_MAX {
		T17_HEX_INPUT[i] = u8((i * 37 + 11) & 0xFF)
	}
	_, err := types.hex_encode_buf(T17_HEX_INPUT[:], T17_HEX_ENCODED[:])
	assert(err == .None, "bench_evm: T17 hex fixture encode failed")
}

@(private)
bench_t17_hex_encode :: proc(
	id: Workload_Id,
	label: string,
	size: int,
	iters: int,
) -> Timing_Result {
	T17_HEX_INPUT[0] = 0x0B
	checksum := FNV_OFFSET
	n, eerr := types.hex_encode_buf(T17_HEX_INPUT[:size], T17_HEX_OUT[:2 * size])
	assert(eerr == .None && n == 2 * size)
	checksum = fnv1a_bytes(checksum, T17_HEX_OUT[:n])
	verify_checksum(id, checksum)

	sink: u64
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< iters {
		T17_HEX_INPUT[0] = u8(i)
		_, err := types.hex_encode_buf(T17_HEX_INPUT[:size], T17_HEX_OUT[:2 * size])
		assert(err == .None)
		sink = bytes_sink(sink, T17_HEX_OUT[:2 * size])
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(id, label, iters, checksum, sink, wall_s, cpu_s)
}

@(private)
bench_t17_hex_decode :: proc(
	id: Workload_Id,
	label: string,
	size: int,
	iters: int,
) -> Timing_Result {
	T17_HEX_ENCODED[0] = '0'
	checksum := FNV_OFFSET
	n, derr := types.hex_decode_buf(string(T17_HEX_ENCODED[:2 * size]), T17_HEX_DEC[:size])
	assert(derr == .None && n == size)
	checksum = fnv1a_bytes(checksum, T17_HEX_DEC[:n])
	verify_checksum(id, checksum)

	sink: u64
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< iters {
		T17_HEX_ENCODED[0] = u8('0' + u8(i % 10))
		_, err := types.hex_decode_buf(string(T17_HEX_ENCODED[:2 * size]), T17_HEX_DEC[:size])
		assert(err == .None)
		sink = bytes_sink(sink, T17_HEX_DEC[:size])
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(id, label, iters, checksum, sink, wall_s, cpu_s)
}

@(private)
bench_hex_encode_32 :: proc() -> Timing_Result {
	return bench_t17_hex_encode(.Hex_Encode_32, "hex_encode_32", 32, HEX_ENC_32_ITERS)
}

@(private)
bench_hex_encode_256 :: proc() -> Timing_Result {
	return bench_t17_hex_encode(.Hex_Encode_256, "hex_encode_256", 256, HEX_ENC_256_ITERS)
}

@(private)
bench_hex_encode_4096 :: proc() -> Timing_Result {
	return bench_t17_hex_encode(.Hex_Encode_4096, "hex_encode_4096", 4096, HEX_ENC_4096_ITERS)
}

@(private)
bench_hex_encode_65536 :: proc() -> Timing_Result {
	return bench_t17_hex_encode(.Hex_Encode_65536, "hex_encode_65536", 65536, HEX_ENC_65536_ITERS)
}

@(private)
bench_hex_decode_32 :: proc() -> Timing_Result {
	return bench_t17_hex_decode(.Hex_Decode_32, "hex_decode_32", 32, HEX_DEC_32_ITERS)
}

@(private)
bench_hex_decode_256 :: proc() -> Timing_Result {
	return bench_t17_hex_decode(.Hex_Decode_256, "hex_decode_256", 256, HEX_DEC_256_ITERS)
}

@(private)
bench_hex_decode_4096 :: proc() -> Timing_Result {
	return bench_t17_hex_decode(.Hex_Decode_4096, "hex_decode_4096", 4096, HEX_DEC_4096_ITERS)
}

@(private)
bench_hex_decode_65536 :: proc() -> Timing_Result {
	return bench_t17_hex_decode(.Hex_Decode_65536, "hex_decode_65536", 65536, HEX_DEC_65536_ITERS)
}
