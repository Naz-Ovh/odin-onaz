package zstd

import "core:testing"

// Tests of encoder_init_max: a reusable Encoder sized for inputs up to max_input.

@(test)
test_encoder_init_max_reuses_sized_tables :: proc(t: ^testing.T) {
	for max_input in ([?]int{1024, 4096, 32768}) {
		e: Encoder
		if err := encoder_init_max(&e, max_input, Encoder_Config{level = 3}, context.allocator); err != .None {
			testing.expectf(t, false, "init max %d failed: %v", max_input, err)
			continue
		}
		defer encoder_destroy(&e)
		out := make([]u8, compress_bound(max_input), context.allocator)
		defer delete(out)
		for size in ([?]int{1, 31, 255, max_input}) {
			source := make([]u8, size, context.allocator)
			for i in 0 ..< size {
				source[i] = u8('a' + (i % 23))
			}
			defer delete(source)
			n, cerr := compress_into(&e, out, source)
			if cerr != .None {
				testing.expectf(t, false, "max %d size %d compress failed: %v", max_input, size, cerr)
				continue
			}
			plain, derr := decompress(out[:n], context.allocator)
			if derr != .None {
				testing.expectf(t, false, "max %d size %d decode failed: %v", max_input, size, derr)
				continue
			}
			defer delete(plain)
			testing.expectf(t, len(plain) == size, "max %d size %d decoded %d", max_input, size, len(plain))
			same := len(plain) == size
			for i in 0 ..< min(len(plain), size) {
				same = same && plain[i] == source[i]
			}
			testing.expect(t, same, "decoded bytes must match")
			// A second call with the same input gives the same frame after reuse.
			n2, cerr2 := compress_into(&e, out, source)
			testing.expect_value(t, cerr2, Error.None)
			testing.expect_value(t, n2, n)
		}
	}
}

@(test)
test_encoder_init_max_refuses_bad_arguments :: proc(t: ^testing.T) {
	e: Encoder
	testing.expect_value(t, encoder_init_max(nil, 1024), Error.Invalid_Argument)
	testing.expect_value(t, encoder_init_max(&e, 0), Error.Invalid_Argument)
	testing.expect_value(t, encoder_init_max(&e, -1), Error.Invalid_Argument)
}
