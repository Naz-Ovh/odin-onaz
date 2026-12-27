package ws_codec

// Core types for a pure RFC 6455 + RFC 7692 WebSocket codec with no I/O.
// Bytes go in, events come out; the caller owns transport and buffers.
// The codec logic was moved here from the sibling onaz:net/ws package
// (frame.odin, utf8.odin, handshake.odin); those files are untouched and
// a later integration task will switch net/ws to this codec.

import "base:runtime"
import deflate "core:compress/deflate"

// Role is which endpoint this codec speaks for. It decides the masking
// rule: a Server must reject unmasked frames and a Client must reject
// masked frames.
Role :: enum {
	Client,
	Server,
}

// Error is the result code of every fallible codec operation. None is
// the zero value and means success; Need_More means the input ended
// mid-frame and the caller should feed the next chunk.
Error :: enum {
	None,
	Need_More,
	Protocol,
	Too_Large,
	UTF8,
	Handshake,
	Buffer_Too_Small,
	Out_Of_Memory,
	Deflate,
	Invalid_Argument,
}

// Opcode is the four-bit WebSocket frame opcode (RFC 6455 §5.2).
Opcode :: enum u8 {
	Continuation = 0x0,
	Text         = 0x1,
	Binary       = 0x2,
	Close        = 0x8,
	Ping         = 0x9,
	Pong         = 0xa,
}

// Message_Kind is the kind of a complete received data message.
Message_Kind :: enum {
	Text,
	Binary,
}

// Message is one complete received data message. For an unfragmented
// frame data slices the caller's feed buffer (zero-copy fast path);
// after fragmented, partial or compressed assembly it slices codec-owned
// storage. Either way data is only valid until the next feed call that
// reuses the storage, so copy it if you need it longer.
Message :: struct {
	kind: Message_Kind,
	data: []u8,
}

// Ping and Pong carry the control frame payload (at most 125 bytes),
// with the same lifetime rule as Message.data.
Ping :: struct {
	data: []u8,
}

Pong :: struct {
	data: []u8,
}

// Close is a received Close frame. code is 1005 when the peer sent no
// status code; reason is the UTF-8 close reason (possibly empty).
Close :: struct {
	code:   u16,
	reason: []u8,
}

// Event is the unit returned by feed: exactly one completed frame or
// reassembled message, or nil when more input is needed.
Event :: union {
	Message,
	Ping,
	Pong,
	Close,
}

// Frame_Header is one decoded RFC 6455 frame header.
Frame_Header :: struct {
	fin:         bool,
	rsv1:        bool,
	rsv2:        bool,
	rsv3:        bool,
	opcode:      Opcode,
	masked:      bool,
	payload_len: u64,
	mask_key:    [4]u8,
}

// Header is one parsed HTTP header with no copying: name and value slice
// the caller's handshake buffer. Writers accept the same shape so a
// caller can round-trip parsed headers.
Header :: struct {
	name:  []u8,
	value: []u8,
}

// DEFAULT_MAX_MESSAGE caps one reassembled (decompressed) message when
// Options.max_message is not set (16 MiB, same default as onaz:net/ws).
DEFAULT_MAX_MESSAGE :: 16 * 1024 * 1024

// MAX_CONTROL_PAYLOAD is the RFC 6455 §5.5 control payload limit.
MAX_CONTROL_PAYLOAD :: 125

// COMPRESSED_SLACK is how far a compressed message payload may exceed
// max_message while assembling; the decompressed output is still capped
// at max_message. Compression of incompressible data grows the payload
// slightly, hence the allowance.
COMPRESSED_SLACK :: 64 * 1024

// Options tunes codec_init. The zero value is usable: max_message falls
// back to DEFAULT_MAX_MESSAGE and permessage-deflate stays disabled.
Options :: struct {
	max_message:       int, // decompressed message cap in bytes; 0 = default
	permessage_deflate: bool, // true when the extension was negotiated
	deflate:           Permessage_Deflate, // the agreed parameters
}

// OPTS_DEFAULT is the zero Options value.
OPTS_DEFAULT :: Options{}

// Parse_State is the feed state machine position.
Parse_State :: enum {
	Header,
	Payload,
}

// Source is a read-only byte source for the streaming inflater: it
// serves one prepared compressed message, then EOF.
Source :: struct {
	data: []u8,
	pos:  int,
}

// Sink captures streaming compressor output into a dynamic buffer.
Sink :: struct {
	out: ^[dynamic]u8,
}

// Codec is one endpoint's parser/encoder state. The zero value is a
// valid empty codec; call codec_init before feed/encode_message and
// codec_destroy when done. Do not copy a live Codec.
Codec :: struct {
	allocator: runtime.Allocator,
	role:      Role,
	opts:      Options,
	max_message: int,
	ready:     bool,

	// Header accumulation across feed calls (split headers).
	hdr_buf:  [14]u8,
	hdr_have: int,
	hdr_need: int,
	hdr:      Frame_Header,

	state:        Parse_State,
	payload_left: int,
	mask_done:    int,

	// Control payload assembly for split control frames.
	ctrl_buf:  [MAX_CONTROL_PAYLOAD]u8,
	ctrl_have: int,

	// Data message assembly (fragmented, partial or compressed).
	frag:            [dynamic]u8,
	frag_active:     bool,
	frag_kind:       Message_Kind,
	frag_compressed: bool,
	utf8:            UTF8_State,

	// Permessage-deflate receive side.
	history:     [dynamic]u8, // last decompressed bytes (takeover only)
	inf_in:      [dynamic]u8, // compressed payload + terminator scratch
	inf_backing: []u8,        // retained field; slice-context inflation needs no backing
	rdr_window:  []u8,        // inflater history window (lazy)
	rdr:         ^deflate.Reader,
	// Working memory lent by the owner for the inflate calls; nil = rdr_window and rdr.
	shared_inflate: ^Inflate_Scratch,
	src:         Source,

	// Permessage-deflate send side.
	enc_scratch: [dynamic]u8, // compressed payload being framed
	comp_out:    [dynamic]u8, // compressor output staging when input aliases out
	comp_sink:   Sink,
	comp_window: []u8, // compressor input window (lazy)
	comp_writer: deflate.Writer,
	comp_ready:  bool,
}
