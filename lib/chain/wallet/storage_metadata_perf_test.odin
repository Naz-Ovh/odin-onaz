package wallet

import "core:crypto/sha2"
import "core:fmt"
import "core:mem"
import "core:testing"
import "core:time"

@(private)
perf_put_u32 :: proc(b: []u8, off: int, v: u32) {
	b[off] = u8(v)
	b[off + 1] = u8(v >> 8)
	b[off + 2] = u8(v >> 16)
	b[off + 3] = u8(v >> 24)
}

@(private, require_results)
perf_make_owal :: proc(blob: []u8, count: int) -> []u8 {
	meta_len := 8 + count * 13
	total := 10 + meta_len + 32 + len(blob) + 32
	data := make([]u8, total)
	copy(data[:4], "OWAL")
	data[4] = 1
	data[5] = 0
	perf_put_u32(data, 6, u32(meta_len))
	meta := data[10:10 + meta_len]
	perf_put_u32(meta, 0, u32(count))
	pos := 4
	for i in 0 ..< count {
		meta[pos] = 0
		perf_put_u32(meta, pos + 1, u32(i))
		perf_put_u32(meta, pos + 5, 0)
		perf_put_u32(meta, pos + 9, 0)
		pos += 13
	}
	perf_put_u32(meta, pos, 0)
	pos = 10 + meta_len + 32
	copy(data[pos:], blob)
	pos += len(blob)
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data[:pos])
	sha2.final(&ctx, data[pos:pos + 32])
	return data
}

@(private)
perf_rechecksum :: proc(data: []u8) {
	body_end := len(data) - 32
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data[:body_end])
	sha2.final(&ctx, data[body_end:])
}

@(private, require_results)
perf_load_seconds :: proc(data: []u8) -> f64 {
	start := time.tick_now()
	loaded, err := wallet_from_bytes(data, context.allocator)
	elapsed := time.duration_seconds(time.tick_since(start))
	if err != Error.None {
		fmt.println("wallet_from_bytes failed", err)
		return elapsed
	}
	wallet_destroy(&loaded)
	return elapsed
}

@(private, require_results)
perf_secret_blob :: proc(t: ^testing.T) -> []u8 {
	w, phrase, err := wallet_create("pw", .W12, context.allocator, LIGHT_KDF)
	testing.expect_value(t, err, Error.None)
	if err != Error.None {
		return nil
	}
	defer wallet_destroy(&w)
	mem.zero_explicit(raw_data(phrase), len(phrase))
	delete(phrase)
	blob := make([]u8, len(w.secret_blob))
	copy(blob, w.secret_blob)
	return blob
}

@(test)
test_metadata_parse_duplicate_scan_is_not_quadratic :: proc(t: ^testing.T) {
	blob := perf_secret_blob(t)
	defer delete(blob)
	small := perf_make_owal(blob, 5000)
	defer delete(small)
	large := perf_make_owal(blob, 15000)
	defer delete(large)
	t_small := perf_load_seconds(small)
	t_large := perf_load_seconds(large)
	ratio := t_large / t_small
	fmt.println("small_s", t_small, "large_s", t_large, "ratio", ratio)
	testing.expect_value(t, ratio < 4.0, true)
}

@(test)
test_metadata_duplicate_rejected_and_temp_freed :: proc(t: ^testing.T) {
	blob := perf_secret_blob(t)
	defer delete(blob)

	// Small duplicate: copied second account index collides with the first.
	small := perf_make_owal(blob, 2)
	defer delete(small)
	copy(small[10 + 4 + 13 + 1:10 + 4 + 13 + 5], small[10 + 4 + 1:10 + 4 + 5])
	perf_rechecksum(small)
	w_small, small_err := wallet_from_bytes(small, context.allocator)
	testing.expect_value(t, small_err, Error.Corrupt)
	if small_err == Error.None {
		wallet_destroy(&w_small)
	}

	// Large duplicate takes the heap key-array path and leaks nothing.
	large := perf_make_owal(blob, 200)
	defer delete(large)
	entry := 14
	last := entry + (200 - 1) * 13
	copy(large[last + 1:last + 5], large[entry + 1:entry + 5])
	perf_rechecksum(large)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	w_large, large_err := wallet_from_bytes(large, alloc)
	testing.expect_value(t, large_err, Error.Corrupt)
	if large_err == Error.None {
		wallet_destroy(&w_large)
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, 0)
}

@(test)
test_metadata_valid_large_parse_frees_temp :: proc(t: ^testing.T) {
	blob := perf_secret_blob(t)
	defer delete(blob)
	data := perf_make_owal(blob, 200)
	defer delete(data)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	loaded, err := wallet_from_bytes(data, alloc)
	testing.expect_value(t, err, Error.None)
	if err == Error.None {
		testing.expect_value(t, len(account_list(&loaded)), 200)
		wallet_destroy(&loaded)
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, 0)
}
