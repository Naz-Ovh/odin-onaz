package ws_server

// Buffers that belong to the loop, not to a connection: the output batch of the chunk that is
// being read, the encode scratch and one spare codec. A connection that waits holds none.

import "base:runtime"
import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"

// BATCH_CAPACITY is how many answer bytes of one received chunk go out in one write.
BATCH_CAPACITY :: 32 * 1024

// LARGE_SEND is the frame size from which the payload is written without being copied.
LARGE_SEND :: 16 * 1024

// SCRATCH_KEEP is the largest encode buffer the loop keeps.
SCRATCH_KEEP :: 256 * 1024

// DEFLATE_KEEP is the largest buffer a connection with permessage-deflate keeps between messages.
DEFLATE_KEEP :: 4 * 1024

// SPARE_CODEC_KEEP is the largest message buffer a spare codec may keep.
SPARE_CODEC_KEEP :: 256 * 1024

// Loop_Buffers is the part of the hub that the connections of one loop share.
Loop_Buffers :: struct {
	batch:       []u8, // allocated on the first use
	batch_len:   int,
	batch_owner: ^Conn, // the connection whose chunk is being read
	// Bytes of batch_owner that wait in the loop and in pending; -1 = not asked since the last
	// write. They only change when this package writes, so a send need not ask each time.
	batch_queued: int,
	scratch:     []u8,
	spare:       ^wc.Codec,
	compressor:  ^wc.Codec, // for connections without server context takeover
	inflate:     wc.Inflate_Scratch, // lent to every codec with permessage-deflate
}

conn_hub :: #force_inline proc(c: ^Conn) -> ^Loop_Hub {
	if c.server != nil {
		return c.server.hub
	}
	return find_hub(c.loop_ptr)
}

release_buffers :: proc(b: ^Loop_Buffers, allocator: runtime.Allocator) {
	delete(b.batch, allocator)
	delete(b.scratch, allocator)
	codec_free(b.spare)
	codec_free(b.compressor)
	wc.inflate_scratch_destroy(&b.inflate)
	b^ = {}
}

// ---------------- batch ----------------

// flush_batch writes the answers gathered for c.
@(require_results)
flush_batch :: proc(c: ^Conn) -> Error {
	hub := conn_hub(c)
	if hub == nil || hub.buffers.batch_owner != c || hub.buffers.batch_len == 0 {
		return .None
	}
	n := hub.buffers.batch_len
	hub.buffers.batch_len = 0
	hub.buffers.batch_queued = -1
	if c.cleaned {
		return .Closed
	}
	// The loop corks the socket while it delivers data, and a cork copies the batch once more.
	// uncork sends what the cork holds already, so the order stays.
	_ = loop.uncork(c.loop_ptr, c.sock)
	if c.cleaned {
		return .Closed
	}
	return write_now(c, hub.buffers.batch[:n])
}

// batch_begin makes c the owner of the batch of its loop. The batch of the outer owner is
// written first, so no bytes mix. It returns that outer owner, to give back with batch_end.
@(require_results)
batch_begin :: proc(c: ^Conn) -> (outer: ^Conn, ok: bool) {
	if c == nil || c.cleaned {
		return nil, false
	}
	hub := conn_hub(c)
	if hub == nil {
		return nil, false
	}
	outer = hub.buffers.batch_owner
	if outer != nil && outer != c {
		_ = flush_batch(outer)
		if c.cleaned {
			return nil, false
		}
		if outer.cleaned {
			outer = nil
		}
	}
	hub.buffers.batch_owner = c
	hub.buffers.batch_queued = -1
	return outer, true
}

// batch_end writes the batch of c and gives ownership back to outer. A cleaned c loses its
// batched bytes. An outer that closed meanwhile is not restored, so no pointer to it stays.
batch_end :: proc(c: ^Conn, outer: ^Conn) {
	if c == nil {
		return
	}
	hub := conn_hub(c)
	if hub == nil {
		return
	}
	b := &hub.buffers
	if b.batch_owner != c && b.batch_owner != nil {
		// Another batch is in progress (ends out of order); leave it alone.
		return
	}
	if b.batch_owner == c {
		if c.cleaned {
			b.batch_len = 0
		} else {
			_ = flush_batch(c)
		}
	}
	if outer != nil && !outer.cleaned {
		b.batch_owner = outer
	} else {
		b.batch_owner = nil
	}
	b.batch_queued = -1
}

// batch_space returns the next n bytes of the batch of c, writing the batch out first when they
// do not fit. It returns false when there is no room for n bytes at all.
@(require_results)
batch_space :: #force_inline proc(c: ^Conn, b: ^Loop_Buffers, n: int) -> ([]u8, bool) {
	if n > len(b.batch) - b.batch_len && !batch_make_room(c, b, n) {
		return nil, false
	}
	at := b.batch_len
	b.batch_len += n
	return b.batch[at:b.batch_len], true
}

// batch_make_room allocates the batch or writes it out.
@(private, require_results)
batch_make_room :: proc(c: ^Conn, b: ^Loop_Buffers, n: int) -> bool {
	if n > BATCH_CAPACITY {
		return false
	}
	if b.batch == nil {
		hub := conn_hub(c)
		batch, err := make([]u8, BATCH_CAPACITY, hub.allocator)
		if err != nil {
			return false
		}
		b.batch = batch
		return true
	}
	return flush_batch(c) == .None
}

// ---------------- scratch ----------------

// scratch_take returns a buffer of need bytes for one encode. own means that the caller
// deletes it with the allocator of the connection; else it is the loop's.
@(require_results)
scratch_take :: proc(c: ^Conn, need: int) -> (buf: []u8, own: bool, ok: bool) {
	hub := conn_hub(c)
	if hub == nil || need > SCRATCH_KEEP {
		temp, err := make([]u8, need, conn_allocator(c))
		return temp, true, err == nil
	}
	if len(hub.buffers.scratch) < need {
		size := max(4096, len(hub.buffers.scratch))
		for size < need {
			size *= 2
		}
		grown, err := make([]u8, size, hub.allocator)
		if err != nil {
			return nil, false, false
		}
		delete(hub.buffers.scratch, hub.allocator)
		hub.buffers.scratch = grown
	}
	return hub.buffers.scratch[:need], false, true
}

// ---------------- codec ----------------

// conn_codec returns the codec of c, or nil while it needs none.
conn_codec :: #force_inline proc(c: ^Conn) -> ^wc.Codec {
	if c.ext == nil {
		return nil
	}
	return c.ext.codec
}

// codec_new allocates and initialises a codec.
@(require_results)
codec_new :: proc(role: wc.Role, opts: wc.Options, allocator: runtime.Allocator) -> (^wc.Codec, bool) {
	codec, err := new(wc.Codec, allocator)
	if err != nil {
		return nil, false
	}
	if wc.codec_init(codec, role, opts, allocator) != .None {
		free(codec, allocator)
		return nil, false
	}
	return codec, true
}

codec_free :: proc(codec: ^wc.Codec) {
	if codec == nil {
		return
	}
	allocator := codec.allocator
	wc.codec_destroy(codec)
	free(codec, allocator)
}

// ensure_codec gives c its codec: a new one, or without permessage-deflate the spare one.
@(require_results)
ensure_codec :: proc(c: ^Conn) -> (^wc.Codec, bool) {
	if !ensure_ext(c) {
		return nil, false
	}
	e := c.ext
	if e.codec != nil {
		return e.codec, true
	}
	opts := wc.Options{max_message = c.max_payload}
	if c.deflate_on {
		opts.permessage_deflate = true
		opts.deflate = {
			server_no_context_takeover = e.deflate.server_no_context_takeover,
			client_no_context_takeover = e.deflate.client_no_context_takeover,
			server_max_window_bits = int(e.deflate.server_max_window_bits),
			client_max_window_bits = int(e.deflate.client_max_window_bits),
		}
	} else if hub := conn_hub(c); hub != nil && hub.buffers.spare != nil && hub.buffers.spare.allocator == e.allocator {
		e.codec = hub.buffers.spare
		hub.buffers.spare = nil
		wc.codec_reuse(e.codec, c.role, c.max_payload)
		return e.codec, true
	}
	codec, ok := codec_new(c.role, opts, e.allocator)
	if ok && c.deflate_on && c.server != nil {
		hub := conn_hub(c)
		if hub != nil && e.allocator == hub.allocator {
			hub.buffers.inflate.allocator = hub.allocator
			codec.shared_inflate = &hub.buffers.inflate
		}
	}
	e.codec = codec
	return codec, ok
}

// encoder_for returns the codec that encodes the next data message of c. A server connection
// without context takeover compresses every message from scratch, so one compressor per loop
// serves all of them and they keep none.
@(require_results)
encoder_for :: proc(c: ^Conn, compress: bool) -> (^wc.Codec, bool) {
	hub := conn_hub(c)
	if c.role != .Server || !compress || hub == nil || !c.ext.deflate.server_no_context_takeover {
		return ensure_codec(c)
	}
	if hub.buffers.compressor == nil {
		opts := wc.Options{permessage_deflate = true, deflate = {server_no_context_takeover = true}}
		made, ok := codec_new(.Server, opts, hub.allocator)
		if !ok {
			return nil, false
		}
		hub.buffers.compressor = made
	}
	return hub.buffers.compressor, true
}

// trim_compressor frees the shared compressor after a message that made its buffer large.
trim_compressor :: proc(c: ^Conn, used: ^wc.Codec) {
	hub := conn_hub(c)
	if hub != nil && used == hub.buffers.compressor && cap(used.enc_scratch) > SCRATCH_KEEP {
		codec_free(used)
		hub.buffers.compressor = nil
	}
}

// release_idle_codec gives up the codec of a server connection that is between messages. A codec
// with permessage-deflate stays, for the compression context, and only gives up large buffers.
release_idle_codec :: proc(c: ^Conn) {
	codec := conn_codec(c)
	if c.role != .Server || codec == nil || !wc.codec_idle(codec) {
		return
	}
	if c.deflate_on {
		wc.codec_trim(codec, DEFLATE_KEEP)
		return
	}
	c.ext.codec = nil
	hub := conn_hub(c)
	if hub != nil && hub.buffers.spare == nil && codec.allocator == hub.allocator && cap(codec.frag) <= SPARE_CODEC_KEEP {
		hub.buffers.spare = codec
		return
	}
	codec_free(codec)
}
