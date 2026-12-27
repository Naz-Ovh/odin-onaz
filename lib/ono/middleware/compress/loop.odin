package ono_compress

import "core:compress/deflate"
import "core:mem"
import zstdpkg "onaz:compress/zstd"

// Per-loop compressor state of the compression middleware: reusable sized zstd encoders and one
// gzip state. The loop creates it on first use, sweeps idle codecs and frees it at the end.

// loop_make makes the compressor state of one loop.
loop_make :: proc(data: rawptr, allocator: mem.Allocator) -> rawptr {
	_ = data
	loop, err := new(Loop, allocator)
	if err != nil {
		return nil
	}
	loop.allocator = allocator
	return rawptr(loop)
}

// loop_free_codecs releases the encoder memory of an idle loop state.
loop_free_codecs :: proc(loop: ^Loop, allocator: mem.Allocator) {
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

// loop_sweep frees compressor states that were not used since the last sweep.
loop_sweep :: proc(data, state: rawptr) {
	_ = data
	if state == nil {
		return
	}
	loop := (^Loop)(state)
	if !loop.used {
		loop_free_codecs(loop, loop.allocator)
	}
	loop.used = false
}

// loop_destroy releases the compressor state of one loop.
loop_destroy :: proc(data, state: rawptr, allocator: mem.Allocator) {
	_ = data
	if state == nil {
		return
	}
	loop := (^Loop)(state)
	loop_free_codecs(loop, allocator)
	free(loop, allocator)
}

// zstd_slot runs one sized zstd encoder of the loop, making it on first use.
zstd_slot :: proc(
	d: ^Data,
	loop: ^Loop,
	slot: ^Zstd_Slot,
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

// pack compresses src into fresh memory of arena with the reusable state of the loop.
pack :: proc(
	d: ^Data,
	loop: ^Loop,
	encoding: Encoding,
	src: []u8,
	arena: mem.Allocator,
) -> ([]u8, bool) {
	switch encoding {
	case .Zstd:
		if len(src) <= ZSTD_SMALL_MAX {
			if !loop.zstd[0].ready {
				loop.zstd[0].max_input = ZSTD_SMALL_MAX
			}
			return zstd_slot(d, loop, &loop.zstd[0], src, arena)
		}
		if len(src) <= ZSTD_MEDIUM_MAX {
			if !loop.zstd[1].ready {
				loop.zstd[1].max_input = ZSTD_MEDIUM_MAX
			}
			return zstd_slot(d, loop, &loop.zstd[1], src, arena)
		}
		return zstd_slot(d, loop, &loop.zstd[2], src, arena)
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
