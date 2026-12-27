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

// Message_Direct_Handler receives one complete message with the
// connection's own user_data and the message kind, without a Conn
// argument. It runs instead of on_message when a route installs it, so
// a wrapper layer can hand messages straight to its own callback.
Message_Direct_Handler :: proc(user_data: rawptr, kind: Message_Kind, data: []u8)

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
// verbatim to every handler except on_message_direct, which receives
// Conn.user_data. All handlers are optional.
Handlers :: struct {
	on_open:           Open_Handler,
	on_message:        Message_Handler,
	on_message_direct: Message_Direct_Handler,
	on_close:          Close_Handler,
	on_pong:           Pong_Handler,
	on_drain:          Drain_Handler,
	user_data:         rawptr,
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

// NO_POS marks a connection that is not in an indexed list (its client or dirty position).
NO_POS :: max(u32)

// Conn_Ext holds the optional state of a connection: a codec for a frame that did not arrive
// whole, bytes waiting for the socket, subscriptions and what only a client needs. A server
// connection has one only while something in it is in use. Every field is zero-valid.
Conn_Ext :: struct {
	allocator:        runtime.Allocator,
	codec:            ^wc.Codec,
	// The negotiated permessage-deflate parameters, for the codec of a server connection.
	deflate:          Deflate_Params,
	frag_send_active: bool,
	frag_text:        bool,
	send_utf8:        wc.UTF8_State,
	selected_sp:      string,

	// Handshake receive buffer (bounded by handshake_max), freed after the handshake.
	hs_buf: []u8,

	// Bytes the loop queue could not take, owned with allocator.
	pending:       []u8,
	pending_start: int,

	// The queued deliveries: the first one here, so that one publication costs no allocation,
	// the rest in pub_queue (len == capacity). pub_queue_len counts both. They point at shared
	// frames owned by Server.pending_frames.
	pub_first:        Pending_Publish,
	pub_queue:        []Pending_Publish,
	pub_queue_len:    int,
	pub_queue_bytes:  u32, // Saturating sum of the queued frame lengths; zero when the queue is empty.

	// Subscriptions: subs has len == capacity and subs_len live entries. sub_map (built
	// once a connection joins more than a few topics) maps a topic to its Sub by pointer.
	subs:            []^Sub,
	subs_len:        int,
	sub_map:         ^Sub_Map,

	client: ^Client_State,
}

// Deflate_Params is wc.Permessage_Deflate as negotiated, in four bytes.
Deflate_Params :: struct {
	server_no_context_takeover: bool,
	client_no_context_takeover: bool,
	server_max_window_bits:     i8, // 0, -1 or 8..15
	client_max_window_bits:     i8,
}

// Client_State is what only a connection made by connect has.
Client_State :: struct {
	handlers:           Handlers,
	handshake_max:      int,
	close_timeout_secs: int,
	client_deflate:     bool,
	client_ctx:         loop.Context, // the socket points at it
	host:               string,
	path:               string,
	hs_key_buf:         [24]u8,
	hs_key_len:         int,
	hs_key:             string,
	offer:              wc.Permessage_Deflate,
	offered_sp:         []string,
	offered_hdr:        []Header,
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
	// max_payload is the message limit (of a server connection the server's unless adopt set one).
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
	// Positions in the server clients list and the dirty batch list; NO_POS when absent.
	// Two u32s keep a quiet Conn within 8 bytes of its former size.
	client_pos: u32,
	dirty_pos:  u32,
}

// Topic is one flat pub/sub topic: an owned name plus its current
// subscribers (server role only). members holds the connections a publish walks and subs, in the
// same order, their records; both have len == capacity and subs_len
// live entries; pos is the index in Server.topics and hash_slot the
// index in the server topic hash table, so removal is constant time.
Topic :: struct {
	name:      string,
	members:   []^Conn,
	subs:      []^Sub,
	subs_len:  int,
	pos:       int,
	hash:      u64,
	hash_slot: int,
}

// Sub_Map is the lazily built topic-to-subscription hash table of a
// connection with many topics: slots has len == capacity (power of
// two), used counts live entries plus tombstones.
Sub_Map :: struct {
	slots: []^Sub,
	used:  int,
}

// Sub is one subscription: the record joining a connection and a topic.
// topic_pos and conn_pos are its places in the two lists, so leaving
// either side swaps the last record in and stays constant time.
Sub :: struct {
	topic:          ^Topic,
	conn:           ^Conn,
	conn_hash_slot: int,
	topic_pos:      u32,
	conn_pos:       u32,
}

// Pending_Publish is one queued pub/sub delivery in a subscriber's
// own queue (Conn.pub_queue), drained by the server post hook at
// the next loop iteration boundary as one corked batch.
Pending_Publish :: struct {
	kind: Message_Kind,
	data: []u8,
}

// Pending_Frame is one encoded frame shared by every queued subscriber
// delivery of that publication. A server-made frame is owned here and
// freed after the drain. A shared frame calls release once instead; it
// may carry both a plain and a compressed form.
Pending_Frame :: struct {
	frame:        []u8,
	compressed:   []u8,
	release:      proc(data: rawptr),
	release_data: rawptr,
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
	// clients and topics are dynamic arrays (len == live count, spare
	// capacity inside); their allocators are set in server_init.
	clients:            [dynamic]^Conn,
	topics:             [dynamic]^Topic,
	// Topic hash table: 0 = empty, -1 = tombstone, else topic index + 1.
	topic_slots:        []i32,
	topic_slots_used:   int,
	topic_seed:         u64, // Random, so a client cannot pick topic names that collide.
	// Reused member snapshot of one shared publish; depth guards nesting.
	pub_snapshot:       []^Conn,
	pub_snapshot_depth: int,
	// pub_dirty and pending_frames are allocated with len == capacity;
	// their _len fields are the live counts of the current batch.
	pub_dirty:          []^Conn,
	pub_dirty_len:      int,
	pending_frames:     []Pending_Frame,
	pending_frames_len: int,
	queued_bytes:       u64, // Frame bytes added since the last drain; an upper bound for any one connection.
	// The arrays of the last batch, kept for the next one.
	spare_dirty:        []^Conn,
	spare_frames:       []Pending_Frame,
	hub:                ^Loop_Hub,
	// route_handlers holds the distinct handler tables adopt was given (see adopt.odin).
	route_handlers:     []^Handlers,
	route_handlers_len: int,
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