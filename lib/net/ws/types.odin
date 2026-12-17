package ws

// Core types and constants for the pure-Odin RFC 6455 WebSocket client.
// Framing, UTF-8 validation and handshake logic live in the shared
// onaz:net/ws/codec package; this package keeps its public API and
// adds transport setup through onaz:net/http (onaz:net/dial for TCP
// and onaz:crypto/tls12 for wss).

import "core:crypto/cert_store"
import "core:time"
import "onaz:net/http"
import wc "onaz:net/ws/codec"

// DEFAULT_MAX_MESSAGE_SIZE caps one reassembled data message when
// Connect_Options.max_message_size is zero (16 MiB).
DEFAULT_MAX_MESSAGE_SIZE :: u64(16 * 1024 * 1024)

// MAX_CONTROL_PAYLOAD is the RFC 6455 section 5.5 limit for control frames.
MAX_CONTROL_PAYLOAD :: 125

// READ_BUFFER_SIZE is the fixed per-connection receive buffer.
READ_BUFFER_SIZE :: 8192

// WRITE_CHUNK_SIZE is the fixed stack chunk used to mask outbound payloads.
WRITE_CHUNK_SIZE :: 4096

// MAX_HANDSHAKE_RESPONSE_BYTES caps one HTTP response head during the
// opening handshake.
MAX_HANDSHAKE_RESPONSE_BYTES :: 16 * 1024

// Error is the result code of every fallible WebSocket operation. None is
// the zero value and means success.
Error :: enum {
	None,
	Transport,
	TLS,
	Handshake,
	Protocol,
	Too_Large,
	Closed,
	UTF8,
	Out_Of_Memory,
	Bad_Url,
	Unsupported_Scheme,
	Need_More,
	Buffer_Too_Small,
}

// Opcode is the four-bit WebSocket frame opcode (RFC 6455 section 5.2).
// It aliases the codec opcode so frame values move between packages.
Opcode :: wc.Opcode

// Message_Kind is the kind of a complete received message.
Message_Kind :: enum {
	Text,
	Binary,
	Close,
}

// Message is one complete received WebSocket message. data is allocated
// with the allocator passed to recv and is owned by the caller; release
// it with delete(msg.data, allocator). For Close messages data holds the
// UTF-8 close reason (possibly empty) and close_code holds the status
// code (1005 when the peer sent no status code).
Message :: struct {
	kind:       Message_Kind,
	data:       []u8,
	close_code: u16,
}

// Header is one extra HTTP request header. It aliases onaz:net/http.Header
// so the shared header validation helper can be reused directly.
Header :: http.Header

// Connect_Options tunes connect. Zero-valued fields take the package or
// onaz:net/http defaults: max_message_size uses DEFAULT_MAX_MESSAGE_SIZE,
// and timeout zero values use the net/http defaults (30 s). A negative
// timeout disables that socket window. permessage_deflate offers the
// RFC 7692 extension with no-context-takeover in both directions (the
// shared-compressor mode); data frames are then compressed when the
// server accepts the extension.
Connect_Options :: struct {
	subprotocols:      []string,
	headers:           []Header,
	max_message_size:  u64,
	connect_timeout:   time.Duration,
	read_timeout:      time.Duration,
	write_timeout:     time.Duration,
	tls_root_store:    ^cert_store.Store,
	permessage_deflate: bool,
}

// CONNECT_DEFAULT is the zero Connect_Options value.
CONNECT_DEFAULT :: Connect_Options{}

// Frame_Header is one decoded RFC 6455 frame header.
Frame_Header :: wc.Frame_Header