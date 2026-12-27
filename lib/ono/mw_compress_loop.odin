package ono

import "core:compress/deflate"
import "core:mem"
import zstdpkg "onaz:compress/zstd"

// Per-loop compressor state of the compression middleware: reusable sized zstd encoders and one
// gzip state. The loop creates it on first use, sweeps idle codecs and frees it at the end.

// compress_loop_make makes the compressor state of one loop.
@(private)
compress_loop_make :: proc(data: rawptr, allocator: mem.Allocator) -> rawptr {
	_ = data
	loop, err := new(Compress_Loop, allocator)
	if err != nil {
		return nil
	}
	loop.allocator = allocator
	return rawptr(loop)
}

// compress_loop_free_codecs releases the encoder memory of an idle loop state.
@(private)
compress_loop_free_codecs :: proc(loop: ^Compress_Loop, allocator: mem.Allocator) {
	for i in 0 ..< len(loop.zstd) {
		if loop.zstd[i].ready {
			zstdpkg.encoder_destroy(&loop.zstd[i].enc)
			loop.zstd[i].ready = false
		}
	}
	if loop.gzip != nil {
		free(loop.gzip, allocator)
		loop.gzip = nil
	}
}

// compress_loop_sweep frees compressor states that were not used since the last sweep.
@(private)
compress_loop_sweep :: proc(data, state: rawptr) {
	_ = data
	if state == nil {
		return
	}
	loop := (^Compress_Loop)(state)
	if !loop.used {
		compress_loop_free_codecs(loop, loop.allocator)
	}
	loop.used = false
}

// compress_loop_destroy releases the compressor state of one loop.
@(private)
compress_loop_destroy :: proc(data, state: rawptr, allocator: mem.Allocator) {
	_ = data
	if state == nil {
		return
	}
	loop := (^Compress_Loop)(state)
	compress_loop_free_codecs(loop, allocator)
	free(loop, allocator)
}

// compress_zstd_slot runs one sized zstd encoder of the loop, making it on first use.
@(private)
compress_zstd_slot :: proc(
	d: ^Compress_Data,
	loop: ^Compress_Loop,
	slot: ^Compress_Zstd_Slot,
	src: []u8,
	arena: mem.Allocator,
) -> ([]u8, bool) {
	loop.used = true
	if !slot.ready {
		cfg := zstdpkg.Encoder_Config{level = d.zstd_level}
		err: zstdpkg.Error
		if slot.max_input > 0 {
			err = zstdpkg.encoder_init_max(&slot.enc, slot.max_input, cfg, loop.allocator)
		} else {
			err = zstdpkg.encoder_init(&slot.enc, cfg, loop.allocator)
		}
		if err != .None {
			return nil, false
		}
		slot.ready = true
	}
	bound := zstdpkg.compress_bound(len(src))
	if bound <= 0 {
		return nil, false
	}
	out, err := make([]u8, bound, arena)
	if err != nil {
		return nil, false
	}
	n, cerr := zstdpkg.compress_into(&slot.enc, out, src)
	if cerr != .None {
		return nil, false
	}
	return out[:n], true
}

// compress_pack compresses src into fresh memory of arena with the reusable state of the loop.
@(private)
compress_pack :: proc(
	d: ^Compress_Data,
	loop: ^Compress_Loop,
	encoding: Encoding,
	src: []u8,
	arena: mem.Allocator,
) -> ([]u8, bool) {
	switch encoding {
	case .Zstd:
		if len(src) <= COMPRESS_ZSTD_SMALL_MAX {
			if !loop.zstd[0].ready {
				loop.zstd[0].max_input = COMPRESS_ZSTD_SMALL_MAX
			}
			return compress_zstd_slot(d, loop, &loop.zstd[0], src, arena)
		}
		if len(src) <= COMPRESS_ZSTD_MEDIUM_MAX {
			if !loop.zstd[1].ready {
				loop.zstd[1].max_input = COMPRESS_ZSTD_MEDIUM_MAX
			}
			return compress_zstd_slot(d, loop, &loop.zstd[1], src, arena)
		}
		return compress_zstd_slot(d, loop, &loop.zstd[2], src, arena)
	case .Gzip:
		loop.used = true
		if loop.gzip == nil {
			state, err := new(deflate.Deflate, loop.allocator)
			if err != nil {
				return nil, false
			}
			loop.gzip = state
		}
		bound := deflate.compress_gzip_bound(len(src))
		if bound < 0 {
			return nil, false
		}
		out, err := make([]u8, bound, arena)
		if err != nil {
			return nil, false
		}
		n, gerr := deflate.compress_gzip_to_slice(loop.gzip, out, src, d.gzip_level)
		if gerr != nil {
			return nil, false
		}
		return out[:n], true
	}
	return nil, false
}
