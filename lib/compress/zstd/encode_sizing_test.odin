package zstd

import "core:mem"
import "core:testing"

// SIZING_LARGEST is one byte past a full block, the last point where a one-shot size changes.
SIZING_LARGEST :: MAX_BLOCK_SIZE + 1

Sizing_Input :: struct {
	name: string,
	data: []u8,
}

sizing_inputs :: proc() -> [4]Sizing_Input {
	phrase := "abcde, "
	pattern := make([]u8, SIZING_LARGEST, context.allocator)
	for i in 0..<len(pattern) {
		pattern[i] = phrase[i % len(phrase)]
	}
	return {
		{"text", make_text(SIZING_LARGEST, 21)},
		{"json", make_json_input(SIZING_LARGEST)},
		{"repeated", pattern},
		{"random", make_random_bytes(SIZING_LARGEST, 9)},
	}
}

sizing_round_trip :: proc(t: ^testing.T, name: string, src: []u8, level: int, cli: bool) {
	comp, cerr := compress(src, level, false, context.allocator)
	if cerr != .None {
		testing.expectf(t, false, "%s %d level %d compress: %v", name, len(src), level, cerr)
		return
	}
	defer delete(comp)
	out, derr := decompress(comp, context.allocator)
	defer delete(out)
	if derr != .None || string(out) != string(src) {
		testing.expectf(t, false, "%s %d level %d decode: %v", name, len(src), level, derr)
	}
	if cli {
		cli_out, ok := zstd_decompress_cli(comp)
		defer delete(cli_out)
		if !ok || string(cli_out) != string(src) {
			testing.expectf(t, false, "%s %d level %d zstd cli decode failed", name, len(src), level)
		}
	}
}

@(test)
test_one_shot_sizes_round_trip :: proc(t: ^testing.T) {
	inputs := sizing_inputs()
	defer for c in inputs {
		delete(c.data)
	}
	for c in inputs {
		for level in MIN_LEVEL..=MAX_LEVEL {
			for size in 0..=2048 {
				sizing_round_trip(t, c.name, c.data[:size], level, false)
			}
			// Table logs change after each power of two; the output buffer near a full block.
			for log in uint(11)..=17 {
				for delta in -1..=1 {
					size := 1 << log + delta
					sizing_round_trip(t, c.name, c.data[:size], level, false)
				}
			}
			for delta in -1..=1 {
				sizing_round_trip(t, c.name, c.data[:ENCODER_OUT_CAP - ENCODER_BLOCK_SLACK + delta], level, false)
			}
		}
	}
}

@(test)
test_one_shot_sizes_zstd_cli :: proc(t: ^testing.T) {
	inputs := sizing_inputs()
	defer for c in inputs {
		delete(c.data)
	}
	sizes := [?]int{0, 1, 7, 255, 256, 257, 1024, 1025, 4097, 16385, 32768, 32769, 65537, SIZING_LARGEST}
	for c in inputs {
		for level in MIN_LEVEL..=MAX_LEVEL {
			for size in sizes {
				sizing_round_trip(t, c.name, c.data[:size], level, true)
			}
		}
	}
}

// Above 32 KiB a one-shot encoder has full tables, so it writes what a reusable Encoder writes.
@(test)
test_one_shot_matches_reused_encoder_above_32k :: proc(t: ^testing.T) {
	inputs := sizing_inputs()
	defer for c in inputs {
		delete(c.data)
	}
	sizes := [?]int{32769, 65535, 65536, 65537, SIZING_LARGEST}
	for level in MIN_LEVEL..=MAX_LEVEL {
		e: Encoder
		if ierr := encoder_init(&e, Encoder_Config{level = level}, context.allocator); ierr != .None {
			testing.expectf(t, false, "init level %d: %v", level, ierr)
			continue
		}
		defer encoder_destroy(&e)
		dst := make([]u8, compress_bound(SIZING_LARGEST), context.allocator)
		defer delete(dst)
		for c in inputs {
			for size in sizes {
				written, werr := compress_into(&e, dst, c.data[:size])
				testing.expect_value(t, werr, Error.None)
				comp, cerr := compress(c.data[:size], level, false, context.allocator)
				testing.expect_value(t, cerr, Error.None)
				defer delete(comp)
				if string(comp) != string(dst[:written]) {
					testing.expectf(t, false, "%s %d level %d differs from a reused Encoder", c.name, size, level)
				}
			}
		}
	}
}

@(test)
test_one_shot_small_input_memory :: proc(t: ^testing.T) {
	src := make_json_input(1024)
	defer delete(src)
	for level in MIN_LEVEL..=MAX_LEVEL {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		alloc := mem.tracking_allocator(&track)
		comp, cerr := compress(src, level, false, alloc)
		testing.expect_value(t, cerr, Error.None)
		// Everything requested counts, as an arena keeps it all until it is reset.
		testing.expectf(t, track.total_memory_allocated <= 32 * 1024,
			"level %d requested %d bytes for 1 KiB", level, track.total_memory_allocated)
		delete(comp, alloc)
	}
}
