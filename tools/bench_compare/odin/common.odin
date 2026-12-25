package bench_compare

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:time"

import types "onaz:chain/evm/types"

FNV_OFFSET :: u64(14695981039346656037)
FNV_PRIME :: u64(1099511628211)
POOL_N :: 33000

Row_Mode :: enum {
	Verify,
	Loop,
}

Row_Fn :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64

Row_Def :: struct {
	id:        string,
	iters:     int,
	alloc_n:   int,
	run:       Row_Fn,
	has_alloc: bool,
}

Row_Result :: struct {
	id:       string,
	checksum: u64,
	has_ns:   bool,
	ns:       f64,
	cpu_ns:   f64,
	has_cpu:  bool,
	allocs:   f64,
	bytes:    f64,
	peak:     i64,
}

fnv_bytes :: proc(hash: u64, data: []u8) -> u64 {
	h := hash
	for b in data {
		h ~= u64(b)
		h *= FNV_PRIME
	}
	return h
}

fnv_str :: proc(hash: u64, s: string) -> u64 {
	return fnv_bytes(hash, transmute([]u8)s)
}

fnv_u8 :: proc(hash: u64, v: u8) -> u64 {
	b := [1]u8{v}
	return fnv_bytes(hash, b[:])
}

fnv_u32 :: proc(hash: u64, v: u32) -> u64 {
	b := [4]u8{
		u8(v >> 24),
		u8(v >> 16),
		u8(v >> 8),
		u8(v),
	}
	return fnv_bytes(hash, b[:])
}

fnv_u64 :: proc(hash: u64, v: u64) -> u64 {
	b := [8]u8{
		u8(v >> 56),
		u8(v >> 48),
		u8(v >> 40),
		u8(v >> 32),
		u8(v >> 24),
		u8(v >> 16),
		u8(v >> 8),
		u8(v),
	}
	return fnv_bytes(hash, b[:])
}

fnv_hash :: proc(hash: u64, h: types.Hash) -> u64 {
	hh := h
	return fnv_bytes(hash, hh[:])
}

fnv_addr :: proc(hash: u64, a: types.Address) -> u64 {
	aa := a
	return fnv_bytes(hash, aa[:])
}

fnv_u256 :: proc(hash: u64, v: types.U256) -> u64 {
	be := types.u256_to_be_bytes(v)
	return fnv_bytes(hash, be[:])
}

consume_hash :: proc(sink: ^u64, h: types.Hash) {
	hh := h
	consume_bytes(sink, hh[:])
}

fnv_hex :: proc(hash: u64, hex: string) -> u64 {
	h := hash
	hex_str := hex
	s := types.strip_hex_prefix(hex_str)
	i := 0
	for i + 1 < len(s) {
		hi, ok1 := types.hex_nibble(s[i])
		lo, ok2 := types.hex_nibble(s[i + 1])
		if !ok1 || !ok2 {
			break
		}
		b := [1]u8{(hi << 4) | lo}
		h = fnv_bytes(h, b[:])
		i += 2
	}
	return h
}

// consume_u64 folds a value without allocating so timed loops keep results live.
consume_u64 :: proc(sink: ^u64, v: u64) {
	sink^ = (sink^ ~ v) * 1099511628211
}

consume_bytes :: proc(sink: ^u64, data: []u8) {
	h := sink^
	for b in data {
		h ~= u64(b)
		h *= FNV_PRIME
	}
	sink^ = h
}

consume_str :: proc(sink: ^u64, s: string) {
	consume_bytes(sink, transmute([]u8)s)
}

measure_loop :: proc(run: Row_Fn, ctx: ^Ctx, iters: int) -> (ns: f64, cpu_ns: f64, sink: u64) {
	c0 := self_cpu_seconds()
	t0 := time.tick_now()
	sink = run(ctx, .Loop, iters)
	elapsed := time.tick_since(t0)
	c1 := self_cpu_seconds()
	ns = f64(elapsed) / f64(iters)
	if c1 > c0 {
		cpu_ns = (c1 - c0) * 1.0e9 / f64(iters)
	} else {
		cpu_ns = -1
	}
	return
}

measure_alloc :: proc(run: Row_Fn, ctx: ^Ctx, iters: int) -> (allocs: i64, bytes: i64, peak: i64) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	_ = run(ctx, .Loop, iters)
	context.allocator = old
	allocs = track.total_allocation_count
	bytes = track.total_memory_allocated
	peak = track.peak_memory_allocated
	return
}

// sorted_json_object_proc is used by the canonical JSON writer.
@(private)
write_json_escaped :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case '"':
			strings.write_string(b, `\"`)
		case '\\':
			strings.write_string(b, `\\`)
		case '\n':
			strings.write_string(b, `\n`)
		case '\r':
			strings.write_string(b, `\r`)
		case '\t':
			strings.write_string(b, `\t`)
		case:
			strings.write_byte(b, c)
		}
	}
	strings.write_byte(b, '"')
}

@(private)
write_json_canonical_value :: proc(b: ^strings.Builder, v: json.Value) -> bool {
	switch val in v {
	case json.Null:
		strings.write_string(b, "null")
	case json.Boolean:
		strings.write_string(b, "true" if val else "false")
	case json.Integer:
		fmt.sbprintf(b, "%d", val)
	case json.Float:
		fmt.sbprintf(b, "%v", val)
	case json.String:
		write_json_escaped(b, val)
	case json.Array:
		strings.write_byte(b, '[')
		for item, i in val {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			if !write_json_canonical_value(b, item) {
				return false
			}
		}
		strings.write_byte(b, ']')
	case json.Object:
		keys := make([dynamic]string, 0, len(val))
		defer delete(keys)
		for k in val {
			append(&keys, k)
		}
		slice.sort(keys[:])
		strings.write_byte(b, '{')
		for k, i in keys {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			write_json_escaped(b, k)
			strings.write_byte(b, ':')
			if !write_json_canonical_value(b, val[k]) {
				return false
			}
		}
		strings.write_byte(b, '}')
	}
	return true
}

// canonical_json returns compact JSON with recursively sorted object keys.
canonical_json :: proc(src: []u8) -> (string, bool) {
	v, err := json.parse_bytes(src, .JSON, true, context.allocator)
	if err != .None {
		return "", false
	}
	defer json.destroy_value(v, context.allocator)
	b := strings.builder_make()
	if !write_json_canonical_value(&b, v) {
		strings.builder_destroy(&b)
		return "", false
	}
	return strings.to_string(b), true
}
