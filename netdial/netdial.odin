package netdial

// A timed TCP connect for callers that cannot wait out the kernel's
// connect retry span: core:net's dial_tcp blocks in connect(2) with
// no window, so a peer that drops SYNs holds the caller for minutes.
// This package hides the per-OS non-blocking connect (poll/select +
// SO_ERROR) behind one portable signature, the way core:net hides
// its own socket code. Import as onaz:netdial.

import "core:net"

// Dial_Error is the outcome vocabulary of dial_tcp_timed. It is a
// plain enum out of this package (no union wrapping): callers map
// it onto their own error type.
Dial_Error :: enum {
	None,
	Timed_Out,
	Refused,
	Unreachable,
	Invalid,
	Io,
}

// endpoint_valid is the shared pre-check every platform file runs:
// a port must be present and fit the u16 wire field.
endpoint_valid :: proc "contextless" (endpoint: net.Endpoint) -> bool {
	return endpoint.port > 0 && endpoint.port <= 0xffff && endpoint.address != nil
}

// dial_tcp_timed (one definition per platform file, bound at
// compile time) connects to endpoint, giving up with Timed_Out
// when the attempt exceeds timeout. On success it returns a
// blocking-mode socket (TCP_NODELAY set) ready for io.
