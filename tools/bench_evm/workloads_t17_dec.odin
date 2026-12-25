// U256 decimal and ETH unit formatting timing/fixtures for T17 R2.
package bench_evm

import "core:time"
import types "onaz:chain/evm/types"

DEC_FMT_ITERS :: 100_000
DEC_PARSE_ITERS :: 50_000
PARSE_UNITS_ITERS :: 100_000
FORMAT_UNITS_ITERS :: 100_000
UNITS_DECIMALS :: u8(18)

T17_DEC_HEX := [4]string{
	"ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
	"0000000000000000000000000000000000000000000000000100000000000000",
	"0000000000000000000000000000000000000000000de0b6b3a7640000000000",
	"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
}

T17_DEC_STRINGS := [4]string{
	"115792089237316195423570985008687907853269984665640564039457584007913129639935",
	"72057594037927936",
	"16777216000000000000000000",
	"514631507721405306298073637848375664226723355710112857507800679889911926255",
}

T17_UNIT_STRINGS := [4]string{
	"1.5",
	"1234.567890123456789",
	"0.000000000000000001",
	"1000000.000000000000000001",
}

T17_DEC_VALUES: [4]types.U256
T17_UNIT_VALUES: [4]types.U256

@(private)
init_t17_dec_fixtures :: proc() {
	for i in 0 ..< 4 {
		v, verr := types.u256_from_hex(T17_DEC_HEX[i])
		assert(verr == .None, "bench_evm: T17 dec hex fixture failed")
		T17_DEC_VALUES[i] = v
		p, perr := types.u256_from_dec(T17_DEC_STRINGS[i])
		assert(perr == .None && p == v, "bench_evm: T17 dec string fixture failed")
		u, uerr := types.parse_units(T17_UNIT_STRINGS[i], UNITS_DECIMALS)
		assert(uerr == .None, "bench_evm: T17 unit fixture failed")
		T17_UNIT_VALUES[i] = u
	}
}

@(private)
bench_t17_decimal_format :: proc() -> Timing_Result {
	checksum := FNV_OFFSET
	buf: [80]u8
	for v in T17_DEC_VALUES {
		s, err := types.u256_to_dec_buf(v, buf[:])
		assert(err == .None)
		checksum = fnv1a_bytes(checksum, transmute([]u8)s)
	}
	verify_checksum(.U256_Decimal_Format, checksum)

	sink: u64
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< DEC_FMT_ITERS {
		s, err := types.u256_to_dec_buf(T17_DEC_VALUES[i & 3], buf[:])
		assert(err == .None)
		sink = bytes_sink(sink, transmute([]u8)s)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.U256_Decimal_Format, "u256_to_dec_buf", DEC_FMT_ITERS,
		checksum, sink, wall_s, cpu_s,
	)
}

@(private)
bench_t17_decimal_parse :: proc() -> Timing_Result {
	checksum := FNV_OFFSET
	for s in T17_DEC_STRINGS {
		v, err := types.u256_from_dec(s)
		assert(err == .None)
		be := types.u256_to_be_bytes(v)
		checksum = fnv1a_bytes(checksum, be[:])
	}
	verify_checksum(.U256_Decimal_Parse, checksum)

	sink: u64
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< DEC_PARSE_ITERS {
		v, err := types.u256_from_dec(T17_DEC_STRINGS[i & 3])
		assert(err == .None)
		sink = word_sink(sink, v)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.U256_Decimal_Parse, "u256_from_dec", DEC_PARSE_ITERS,
		checksum, sink, wall_s, cpu_s,
	)
}

@(private)
bench_t17_parse_units :: proc() -> Timing_Result {
	checksum := FNV_OFFSET
	for s in T17_UNIT_STRINGS {
		v, err := types.parse_units(s, UNITS_DECIMALS)
		assert(err == .None)
		be := types.u256_to_be_bytes(v)
		checksum = fnv1a_bytes(checksum, be[:])
	}
	verify_checksum(.Parse_Units, checksum)

	sink: u64
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< PARSE_UNITS_ITERS {
		v, err := types.parse_units(T17_UNIT_STRINGS[i & 3], UNITS_DECIMALS)
		assert(err == .None)
		sink = word_sink(sink, v)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Parse_Units, "parse_units", PARSE_UNITS_ITERS,
		checksum, sink, wall_s, cpu_s,
	)
}

@(private)
bench_t17_format_units :: proc() -> Timing_Result {
	checksum := FNV_OFFSET
	buf: [160]u8
	for v in T17_UNIT_VALUES {
		s, err := types.format_units_buf(v, UNITS_DECIMALS, buf[:])
		assert(err == .None)
		checksum = fnv1a_bytes(checksum, transmute([]u8)s)
	}
	verify_checksum(.Format_Units, checksum)

	sink: u64
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< FORMAT_UNITS_ITERS {
		s, err := types.format_units_buf(T17_UNIT_VALUES[i & 3], UNITS_DECIMALS, buf[:])
		assert(err == .None)
		sink = bytes_sink(sink, transmute([]u8)s)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Format_Units, "format_units", FORMAT_UNITS_ITERS,
		checksum, sink, wall_s, cpu_s,
	)
}
