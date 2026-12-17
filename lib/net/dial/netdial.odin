package dial

// A timed TCP connect for callers that cannot wait out the kernel's
// connect retry span: core:net's dial_tcp blocks in connect(2) with
// no window, so a peer that drops SYNs holds the caller for minutes.
// This package hides the per-OS non-blocking connect (poll/select +
// SO_ERROR) behind one portable signature, the way core:net hides
// its own socket code. Import as onaz:net/dial.
//
// On top of the single-endpoint timed connect, dial_host and
// dial_endpoints implement RFC 8305 Happy Eyeballs racing: addresses
// interleave families (IPv6 first), the next attempt starts after a
// stagger while earlier ones are still pending, the first success
// wins and the rest are closed, every attempt has its own deadline
// under an optional overall deadline, and a Cancel_Token lets
// another thread abort the dial promptly. The racing loop is
// portable; only the connect primitives (dial_begin, dial_wait_any,
// dial_finish) live in the per-OS files.

import "core:net"
import "core:sync"
import "core:time"

// Dial_Error is the outcome vocabulary of the dial procs. It is a
// plain enum out of this package (no union wrapping): callers map
// it onto their own error type.
Dial_Error :: enum {
	None,
	Timed_Out,
	Refused,
	Unreachable,
	Invalid,
	Io,
	Cancelled,
	Resolve_Failed,
}

// endpoint_valid is the shared pre-check every platform file runs:
// a port must be present and fit the u16 wire field.
endpoint_valid :: proc "contextless" (endpoint: net.Endpoint) -> bool {
	return endpoint.port > 0 && endpoint.port <= 0xffff && endpoint.address != nil
}

// Cancel_Token is a one-way cancellation flag for a dial in progress
// on another thread. The zero value is valid and not cancelled.
// The token is borrowed by Dial_Options for the dial only; the
// caller owns it and must keep it alive until the dial returns.
Cancel_Token :: struct {
	state: u32,
}

// cancel_token_cancel triggers tok. Safe to call concurrently with
// a dial and more than once; after it returns the dial aborts with
// Dial_Error.Cancelled (promptly: the race loop caps its waits at
// 10 ms slices while a token is attached).
cancel_token_cancel :: proc(tok: ^Cancel_Token) {
	if tok == nil {
		return
	}
	// Seq_Cst store: the flag publishes nothing but itself, so the
	// default sequentially-consistent atomic is the whole contract.
	sync.atomic_store(&tok.state, u32(1))
}

// cancel_token_is_cancelled reports whether tok was triggered.
cancel_token_is_cancelled :: proc(tok: ^Cancel_Token) -> bool {
	if tok == nil {
		return false
	}
	// Seq_Cst load, pairing the store in cancel_token_cancel.
	return sync.atomic_load(&tok.state) != 0
}

// DEFAULT_STAGGER is the RFC 8305 delay between attempt starts when
// Dial_Options.stagger is zero.
DEFAULT_STAGGER :: 250 * time.Millisecond

// DEFAULT_ATTEMPT_TIMEOUT bounds one attempt when neither
// Dial_Options.attempt_timeout nor a positive overall_timeout
// gives it a window.
DEFAULT_ATTEMPT_TIMEOUT :: 30 * time.Second

// MAX_RACE_ENDPOINTS caps how many resolved addresses one dial
// races, in family-interleaved order.
MAX_RACE_ENDPOINTS :: 32

// Dial_Options tunes dial_host and dial_endpoints. Zero fields take
// defaults: stagger is DEFAULT_STAGGER (a negative stagger races
// sequentially: the next attempt starts only after the previous
// one fails), attempt_timeout falls back to overall_timeout when
// positive, then DEFAULT_ATTEMPT_TIMEOUT (values <= 0 mean that
// fallback, they never disable the window), and overall_timeout
// <= 0 means no overall deadline beyond the per-attempt ones.
// cancel, when non-nil, aborts the dial promptly once triggered.
Dial_Options :: struct {
	overall_timeout: time.Duration,
	attempt_timeout: time.Duration,
	stagger:         time.Duration,
	cancel:          ^Cancel_Token,
}

// dial_begin, dial_wait_any and dial_finish are the per-OS connect
// primitives (one definition per platform file, bound at compile
// time). dial_begin starts a non-blocking connect: pending is true
// when the connect is still in flight (the caller owns the socket
// either way), and an immediate failure closes the socket and
// returns its error. dial_wait_any waits up to timeout for any of
// socks to become connect-ready and reports the first such index
// (ready false means the slice expired with nothing ready).
// dial_finish takes the SO_ERROR verdict on a ready socket and, on
// success, returns it in blocking mode with TCP_NODELAY set,
// ready for io; on failure the caller closes the socket.

// dial_tcp_timed connects to endpoint, giving up with Timed_Out
// when the attempt exceeds timeout. On success it returns a
// blocking-mode socket (TCP_NODELAY set) ready for io.
@(require_results)
dial_tcp_timed :: proc(endpoint: net.Endpoint, timeout: time.Duration) -> (socket: net.TCP_Socket, err: Dial_Error) {
	tcp, pending, berr := dial_begin(endpoint)
	if berr != .None {
		return {}, berr
	}
	if !pending {
		return tcp, .None
	}
	budget := timeout
	if budget < 0 {
		budget = 0
	}
	deadline := time.tick_add(time.tick_now(), budget)
	one := [1]net.TCP_Socket{tcp}
	for {
		remaining := time.tick_diff(time.tick_now(), deadline)
		if remaining <= 0 {
			net.close(tcp)
			return {}, .Timed_Out
		}
		_, ready, werr := dial_wait_any(one[:], remaining)
		if werr != .None {
			net.close(tcp)
			return {}, werr
		}
		if !ready {
			continue
		}
		if ferr := dial_finish(tcp); ferr != .None {
			net.close(tcp)
			return {}, ferr
		}
		return tcp, .None
	}
}
