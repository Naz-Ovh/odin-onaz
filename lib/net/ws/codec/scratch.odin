package ws_codec

// Memory of the permessage-deflate state: what may be shared between codecs, and what an idle
// codec can give back.

import "base:runtime"
import deflate "core:compress/deflate"

// Inflate_Scratch is the working memory of one inflate call. Codecs that are never fed at the
// same time may share one; inflate_scratch_destroy frees it. The zero value needs allocator.
Inflate_Scratch :: struct {
	allocator: runtime.Allocator,
	window:    []u8,
	reader:    ^deflate.Reader,
}

@(private)
inflate_buffers_make :: proc(window: ^[]u8, reader: ^^deflate.Reader, allocator: runtime.Allocator) -> Error {
	if window^ == nil {
		// 32 KiB history plus a 128 KiB decode chunk plus slack.
		w, werr := make([]u8, 32768 + 131072 + 1024, allocator)
		if werr != nil {
			return .Out_Of_Memory
		}
		window^ = w
	}
	if reader^ == nil {
		r, rerr := new(deflate.Reader, allocator)
		if rerr != nil {
			return .Out_Of_Memory
		}
		reader^ = r
	}
	return .None
}

inflate_scratch_destroy :: proc(s: ^Inflate_Scratch) {
	delete(s.window, s.allocator)
	if s.reader != nil {
		free(s.reader, s.allocator)
	}
	s^ = {}
}

// codec_trim frees the buffers of an idle codec that hold more than keep bytes. The
// compression state, which the next message needs, stays.
codec_trim :: proc(c: ^Codec, keep: int) {
	trim_buffer(&c.frag, keep)
	trim_buffer(&c.inf_in, keep)
	trim_buffer(&c.enc_scratch, keep)
	trim_buffer(&c.comp_out, keep)
}

@(private)
trim_buffer :: proc(b: ^[dynamic]u8, keep: int) {
	if cap(b^) <= keep {
		return
	}
	allocator := b.allocator
	delete(b^)
	b^ = dyn_with(allocator)
}
