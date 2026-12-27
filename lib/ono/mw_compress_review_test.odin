package ono

import "core:compress/deflate"
import "core:testing"
import zstdpkg "onaz:compress/zstd"

// Review test for the compressor sweep: idle encoders are freed, used ones stay for one sweep.

@(test)
test_compress_loop_sweep_frees_idle_codecs :: proc(t: ^testing.T) {
	loop := new(Compress_Loop, context.allocator)
	if !testing.expect(t, loop != nil, "loop state") {
		return
	}
	loop.allocator = context.allocator
	cfg := zstdpkg.Encoder_Config{level = 3}
	if !testing.expect_value(t, zstdpkg.encoder_init(&loop.zstd[0].enc, cfg, context.allocator), zstdpkg.Error.None) {
		free(loop, context.allocator)
		return
	}
	loop.zstd[0].ready = true
	gzip, gerr := new(deflate.Deflate, context.allocator)
	if gerr == nil {
		loop.gzip = gzip
	}
	loop.used = true
	compress_loop_sweep(nil, rawptr(loop))
	testing.expect(t, loop.zstd[0].ready, "a used encoder survives the sweep")
	testing.expect(t, loop.gzip != nil, "a used gzip state survives the sweep")
	testing.expect(t, !loop.used, "the sweep clears the used mark")
	compress_loop_sweep(nil, rawptr(loop))
	testing.expect(t, !loop.zstd[0].ready, "an idle encoder is freed")
	testing.expect(t, loop.gzip == nil, "an idle gzip state is freed")
	compress_loop_destroy(nil, rawptr(loop), context.allocator)
}
