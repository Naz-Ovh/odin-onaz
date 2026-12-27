package ws_server

// Async WebSocket server and client on onaz:net/loop, built on the
// pure onaz:net/ws/codec (RFC 6455 + RFC 7692 permessage-deflate).
// The server lives in server.odin, the client (same package, client
// role) in client.odin; both share the connection core in conn.odin
// and send.odin. See README.md for the full API in two tiers.

import "base:runtime"
import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"

// DEFAULT_MAX_PAYLOAD caps one reassembled (decompressed) message
// when max_payload is zero (16 MiB, the codec default).
DEFAULT_MAX_PAYLOAD :: 16 * 1024 * 1024

// DEFAULT_MAX_BACKPRESSURE is the buffered-bytes ceiling applied when
// max_backpressure is zero (64 KiB, the uWebSockets default).
DEFAULT_MAX_BACKPRESSURE :: 64 * 1024

// DEFAULT_HANDSHAKE_MAX bounds the per-connection handshake buffer
// when handshake_max_bytes is zero (16 KiB).
DEFAULT_HANDSHAKE_MAX :: 16 * 1024

// DEFAULT_CLOSE_TIMEOUT_SECS bounds the close handshake when
// close_timeout_secs is zero. The loop timer rounds up to its
// 4-second sweep tick, so small values still wait for the next tick.
DEFAULT_CLOSE_TIMEOUT_SECS :: 5

// Error is the result code of every fallible async WebSocket call.
Error :: enum {
	None,
	Invalid,
	Closed,
	Handshake,
	Protocol,
	Too_Large,
	UTF8,
	Out_Of_Memory,
	Buffer_Too_Small,
	Unsupported,
	Capacity,
	System,
}

// Send_Result separates an accepted send from a backpressure drop.
Send_Result :: enum {
	Sent,
	Dropped,
	Closed,
}

// Message_Kind is the kind of a complete received data message.
Message_Kind :: enum {
	Text,
	Binary,
}

// Header is one extra HTTP header with string values (client offers).
Header :: struct {
	name:  string,
	value: string,
}

// Message_Handler receives one complete message. data is valid only
// for the duration of the call: copy it to retain it (or publish it,
// which copies, or echo it with send_text/send_binary, which encode
// synchronously). Whole unfragmented frames are zero-copy slices of
// the loop receive buffer that the codec unmasked in place.
Message_Handler :: proc(user_data: rawptr, c: ^Conn, kind: Message_Kind, data: []u8)

// Close_Handler is called exactly once per connection when its close
// is determined: the peer's Close status code (1005 when the peer
// sent none), a fatal protocol error code (1002/1007/1009/1013), a
// handshake failure (1002), or 1006 when the transport ends without
// a Close frame. The Conn is still valid during the call and invalid
// after it returns if the connection has terminated.
Close_Handler :: proc(user_data: rawptr, c: ^Conn, code: u16, reason: []u8)

// Open_Handler is called when a connection becomes usable: for the
// server after the 101 response is queued, for the client after the
// 101 response validates.
Open_Handler :: proc(user_data: rawptr, c: ^Conn)

// Pong_Handler receives a Pong payload (valid during the call).
Pong_Handler :: proc(user_data: rawptr, c: ^Conn, data: []u8)

// Drain_Handler is called when the socket drains after backpressure
// (the loop writable event with no overflow bytes left to flush).
Drain_Handler :: proc(user_data: rawptr, c: ^Conn)

// Handlers bundles the per-connection callbacks. user_data is passed
// verbatim to every handler. All handlers are optional.
Handlers :: struct {
	on_open:    Open_Handler,
	on_message: Message_Handler,
	on_close:   Close_Handler,
	on_pong:    Pong_Handler,
	on_drain:   Drain_Handler,
	user_data:  rawptr,
}

// Server_Options tunes listen. Zero values take defaults documented
// per field. max_backpressure: 0 selects DEFAULT_MAX_BACKPRESSURE,
// -1 disables the limit (unbounded overflow buffering), a positive
// value caps buffered bytes: a send that finds the buffered amount
// already above the cap is dropped (Send_Result.Dropped), or closes
// the connection when close_on_backpressure_limit is set.
// shared_compressor forces server_no_context_takeover in the
// negotiated permessage-deflate parameters (one reset compressor per
// message, no per-connection compressor state); without it the
// negotiated takeover mode is dedicated per connection.
Server_Options :: struct {
	max_payload:                  int,
	max_backpressure:             int,
	close_on_backpressure_limit:  bool,
	idle_timeout_secs:            int,
	ping_on_idle:                 bool,
	close_timeout_secs:           int,
	handshake_max_bytes:          int,
	permessage_deflate:           bool,
	deflate_caps:                 wc.Deflate_Caps,
	shared_compressor:            bool,
	subprotocols:                 []string,
	handlers:                     Handlers,
}

// SERVER_DEFAULT is the zero Server_Options value.
SERVER_DEFAULT :: Server_Options{}

// Client_Options tunes connect. It mirrors Server_Options for the
// data-path knobs. Addresses are resolved by the caller: connect
// takes a resolved net.Endpoint (see client.odin; onaz:net/dns's
// blocking resolve or its state machine can run off the loop thread
// to produce it). Subprotocol and header slices are cloned at
// connect time and may be freed by the caller afterwards.
Client_Options :: struct {
	max_payload:                 int,
	max_backpressure:            int,
	close_on_backpressure_limit: bool,
	idle_timeout_secs:           int,
	ping_on_idle:                bool,
	close_timeout_secs:          int,
	handshake_max_bytes:         int,
	permessage_deflate:          bool,
	subprotocols:                []string,
	headers:                     []Header,
	handlers:                    Handlers,
}

// CLIENT_DEFAULT is the zero Client_Options value.
CLIENT_DEFAULT :: Client_Options{}

Conn_State :: enum u8 {
	Handshake,
	Open,
	Closing,
	Closed,
}

Timer_Purpose :: enum u8 {
	None,
	Idle,
	Close,
}

// Conn_Ext holds the larger, mostly optional per-connection state:
// the codec, client handshake state, send/overflow/batch buffers,
// pub/sub subscriptions and queues, and the client copy of handlers.
// A server connection frees this extension once its handshake finishes
// if nothing in it is still live (no deflate, subprotocol, on_open
// sends/subscriptions or leftover frames), so idle server connections
// keep only the small Conn core. Every field is zero-valid and lazily
// allocated through ensure_ext.
Conn_Ext :: struct {
	allocator:          runtime.Allocator,
	max_payload:        int,
	handshake_max:      int,
	close_timeout_secs: int,
	handlers:          Handlers,
	codec:             wc.Codec,
	codec_initialized: bool,
	client_deflate:    bool,
	frag_send_active:  bool,
	frag_text:         bool,
	send_utf8:         wc.UTF8_State,

	// Client-only owned handshake state.
	client_ctx:  loop.Context,
	host:        string,
	path:        string,
	hs_key_buf:  [24]u8,
	hs_key_len:  int,
	hs_key:      string,
	offer:       wc.Permessage_Deflate,
	offered_sp:  []string,
	offered_hdr: []Header,
	selected_sp: string,

	// Handshake receive buffer (bounded by handshake_max).
	hs_buf: []u8,

	// Send path: overflow bytes the loop queue could not take, plus
	// the reusable encode scratch (owned with allocator).
	pending:       []u8,
	pending_start: int,
	// Upper bound on buffered_amount derived from bytes handed to
	// raw_write since the last exact queued_bytes query; lets the
	// per-message backpressure check skip socket lookups while below
	// the limit.
	write_hint: int,
	enc_scratch: []u8,
	// Per-receive-chunk output batch: while batch_active, raw_write
	// appends encoded bytes here and process_feed flushes them in one
	// loop write at the end of the chunk (or at the size threshold).
	send_batch:       []u8,
	send_batch_len:   int,
	batch_active:     bool,
	batch_wrote_loop: bool,
	// pub_queue is allocated with len == capacity; pub_queue_len is
	// the number of live entries. Entries hold shared frames owned by
	// Server.pending_frames, never freed per connection.
	pub_queue:     []Pending_Publish,
	pub_queue_len: int,

	subs: []string,
}

// Conn is one async WebSocket connection (either role). It is owned
// by the loop callbacks: allocated on accept/connect, freed when the
// loop closes the socket. Handlers receive it during calls only.
// Do not copy or retain it past the handler call.
// The words come first and the small fields last, so the struct has no padding between them.
Conn :: struct {
	loop_ptr:    ^loop.Loop,
	sock:        loop.Socket,
	server:      ^Server,
	ext:         ^Conn_Ext,
	// handlers is the live table: the server's own, one made by adopt, or the client's copy.
	handlers:    ^Handlers,
	// user_data is the application's pointer for this connection. The library never reads it.
	user_data:   rawptr,
	// max_payload is the message limit of a server connection (the server's unless adopt set one).
	max_payload: int,

	// Tuning copied from the options at creation.
	bp_limit:    int, // 0 = unlimited (no drop check)
	idle_secs:   int,

	role:          wc.Role,
	state:         Conn_State,
	timer_purpose: Timer_Purpose,
	codec_ready:   bool,
	deflate_on:    bool,
	close_on_bp:   bool,
	ping_on_idle:  bool,
	cleaned:       bool,
	dead:          bool,
	close_sent:    bool,
	close_received: bool,
	notified:      bool,
	ping_pending:  bool,
}

// Topic is one flat pub/sub topic: an owned name plus its current
// subscribers (server role only).
Topic :: struct {
	name: string,
	subs: []^Conn,
}

// Pending_Publish is one queued pub/sub delivery in a subscriber's
// own queue (Conn.pub_queue), drained by the server post hook at
// the next loop iteration boundary as one corked batch.
Pending_Publish :: struct {
	kind: Message_Kind,
	data: []u8,
}

// Pending_Frame is one owned encoded frame shared by every queued
// subscriber delivery of that publication.
Pending_Frame :: struct {
	frame: []u8,
}

// Server owns one listener, its connections and the pub/sub store.
// Create it with listen (high level) or server_init (low level),
// release it with server_destroy before destroying the loop.
Server :: struct {
	loop_ptr:           ^loop.Loop,
	allocator:          runtime.Allocator,
	opts:               Server_Options,
	listener:           loop.Socket,
	conn_ctx:           loop.Context,
	clients:            []^Conn,
	topics:             []Topic,
	// pub_dirty and pending_frames are allocated with len == capacity;
	// their _len fields are the live counts of the current batch.
	pub_dirty:          []^Conn,
	pub_dirty_len:      int,
	pending_frames:     []Pending_Frame,
	pending_frames_len: int,
	hub:                ^Loop_Hub,
	// route_handlers holds the distinct handler tables adopt was given (see adopt.odin).
	route_handlers:     []^Handlers,
	destroyed:          bool,
}

map_loop_error :: proc(err: loop.Error) -> Error {
	switch err {
	case .None:
		return .None
	case .Invalid:
		return .Invalid
	case .Unsupported:
		return .Unsupported
	case .Permission_Denied, .System:
		return .System
	case .Capacity:
		return .Capacity
	case .Allocation:
		return .Out_Of_Memory
	case .Backpressure:
		return .Buffer_Too_Small
	case .Closed:
		return .Closed
	}
	return .System
}

map_codec_error :: proc(err: wc.Error) -> Error {
	switch err {
	case .None:
		return .None
	case .Need_More:
		return .Buffer_Too_Small
	case .Protocol, .Handshake, .Invalid_Argument:
		return .Protocol
	case .Too_Large:
		return .Too_Large
	case .UTF8:
		return .UTF8
	case .Buffer_Too_Small:
		return .Buffer_Too_Small
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Deflate:
		return .Protocol
	}
	return .Protocol
}

// normalize_server_options applies the documented defaults and
// reports invalid combinations. Pure: no allocation.
normalize_server_options :: proc(opts: Server_Options) -> (Server_Options, bool) {
	out := opts
	if out.max_payload == 0 {
		out.max_payload = DEFAULT_MAX_PAYLOAD
	}
	if out.max_payload < 0 || out.idle_timeout_secs < 0 || out.idle_timeout_secs > 1020 ||
	   out.close_timeout_secs < 0 || out.close_timeout_secs > 1020 {
		return {}, false
	}
	if out.max_backpressure == 0 {
		out.max_backpressure = DEFAULT_MAX_BACKPRESSURE
	} else if out.max_backpressure == -1 {
		out.max_backpressure = 0
	} else if out.max_backpressure < 0 {
		return {}, false
	}
	if out.handshake_max_bytes == 0 {
		out.handshake_max_bytes = DEFAULT_HANDSHAKE_MAX
	}
	if out.handshake_max_bytes < 64 || out.handshake_max_bytes > 256 * 1024 {
		return {}, false
	}
	if out.close_timeout_secs == 0 {
		out.close_timeout_secs = DEFAULT_CLOSE_TIMEOUT_SECS
	}
	return out, true
}

normalize_client_options :: proc(opts: Client_Options) -> (Client_Options, bool) {
	out := opts
	if out.max_payload == 0 {
		out.max_payload = DEFAULT_MAX_PAYLOAD
	}
	if out.max_payload < 0 || out.idle_timeout_secs < 0 || out.idle_timeout_secs > 1020 ||
	   out.close_timeout_secs < 0 || out.close_timeout_secs > 1020 {
		return {}, false
	}
	if out.max_backpressure == 0 {
		out.max_backpressure = DEFAULT_MAX_BACKPRESSURE
	} else if out.max_backpressure == -1 {
		out.max_backpressure = 0
	} else if out.max_backpressure < 0 {
		return {}, false
	}
	if out.handshake_max_bytes == 0 {
		out.handshake_max_bytes = DEFAULT_HANDSHAKE_MAX
	}
	if out.handshake_max_bytes < 64 || out.handshake_max_bytes > 256 * 1024 {
		return {}, false
	}
	if out.close_timeout_secs == 0 {
		out.close_timeout_secs = DEFAULT_CLOSE_TIMEOUT_SECS
	}
	return out, true
}

// buf_append grows a manually owned []u8 (allocator-owned) by data.
// On allocation failure it returns the old buffer and false.
buf_append :: proc(buf: []u8, data: []u8, allocator: runtime.Allocator) -> ([]u8, bool) {
	if len(data) == 0 {
		return buf, true
	}
	need := len(buf) + len(data)
	if need < len(buf) {
		return buf, false
	}
	if need <= len(buf) {
		return buf, true
	}
	grown, aerr := make([]u8, need, allocator)
	if aerr != nil {
		return buf, false
	}
	copy(grown, buf)
	copy(grown[len(buf):], data)
	delete(buf, allocator)
	return grown, true
}

clone_string :: proc(s: string, allocator: runtime.Allocator) -> (string, bool) {
	out, aerr := make([]u8, len(s), allocator)
	if aerr != nil {
		return "", false
	}
	copy(out, transmute([]u8)s)
	return transmute(string)out, true
}

free_string :: proc(s: string, allocator: runtime.Allocator) {
	if len(s) > 0 {
		delete(transmute([]u8)s, allocator)
	}
}