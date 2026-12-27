package dial

// Happy Eyeballs (RFC 8305) racing over resolved addresses, plus
// host-name resolution through core:net. This file is portable:
// the connect itself stays in the per-OS primitives declared in
// netdial.odin, driven here one event wait at a time. No threads
// are spawned. Only the endpoint slice resolve_endpoints returns
// comes from the caller's allocator (dial_host frees it); a name
// lookup works in a private arena that dies with the call.

import "base:runtime"
import "core:mem"
import "core:net"
import "core:time"

// LOOKUP_BLOCK_SIZE is the smallest block of a name lookup's arena.
LOOKUP_BLOCK_SIZE :: 16 * mem.Kilobyte

// resolved_options is Dial_Options with defaults applied.
resolved_options :: struct {
	overall:    time.Duration, // <= 0: no overall deadline
	attempt:    time.Duration, // always > 0
	stagger:    time.Duration,
	sequential: bool,
	cancel:     ^Cancel_Token,
}

normalize_options :: proc(options: Dial_Options) -> resolved_options {
	out: resolved_options
	out.overall = options.overall_timeout
	out.cancel = options.cancel
	if options.stagger < 0 {
		out.sequential = true
	} else if options.stagger == 0 {
		out.stagger = DEFAULT_STAGGER
	} else {
		out.stagger = options.stagger
	}
	if options.attempt_timeout > 0 {
		out.attempt = options.attempt_timeout
	} else if options.overall_timeout > 0 {
		out.attempt = options.overall_timeout
	} else {
		out.attempt = DEFAULT_ATTEMPT_TIMEOUT
	}
	return out
}

// interleave_endpoints writes v6/v4 endpoints into out alternating
// families, IPv6 first (RFC 8305 section 4), preserving each
// family's own order, and returns how many were written.
interleave_endpoints :: proc(v6, v4, out: []net.Endpoint) -> int {
	written := 0
	i6, i4 := 0, 0
	for written < len(out) && (i6 < len(v6) || i4 < len(v4)) {
		if i6 < len(v6) {
			out[written] = v6[i6]
			written += 1
			i6 += 1
		}
		if written >= len(out) {
			break
		}
		if i4 < len(v4) {
			out[written] = v4[i4]
			written += 1
			i4 += 1
		}
	}
	return written
}

// collect_family copies one DNS record family's addresses into
// endpoints (port attached), skipping other record kinds and
// duplicates already present.
@(require_results)
collect_family :: proc(records: []net.DNS_Record, port: int, endpoints: ^[dynamic]net.Endpoint) -> mem.Allocator_Error {
	for record in records {
		address: net.Address
		#partial switch r in record {
		case net.DNS_Record_IP4:
			address = r.address
		case net.DNS_Record_IP6:
			address = r.address
		case:
			continue
		}
		ep := net.Endpoint{address = address, port = port}
		duplicate := false
		for existing in endpoints^ {
			if existing.address == ep.address {
				duplicate = true
				break
			}
		}
		if !duplicate {
			append(endpoints, ep) or_return
		}
	}
	return nil
}

// lookup_families queries host for both address families through
// core:net. Everything it allocates, the results included, comes
// from context.allocator, which the caller releases as a whole.
@(require_results)
lookup_families :: proc(host: string, port: int) -> (v6, v4: []net.Endpoint, err: Dial_Error) {
	v6s := make([dynamic]net.Endpoint)
	v4s := make([dynamic]net.Endpoint)
	recs6, _ := net.get_dns_records_from_os(host, .IP6)
	if collect_family(recs6, port, &v6s) != nil {
		return nil, nil, .Io
	}
	recs4, _ := net.get_dns_records_from_os(host, .IP4)
	if collect_family(recs4, port, &v4s) != nil {
		return nil, nil, .Io
	}
	if len(v6s) + len(v4s) == 0 {
		ep4, ep6, rerr := net.resolve(host)
		if rerr != nil {
			return nil, nil, .Resolve_Failed
		}
		if ep6.address != nil {
			ep6.port = port
			if _, aerr := append(&v6s, ep6); aerr != nil {
				return nil, nil, .Io
			}
		}
		if ep4.address != nil {
			ep4.port = port
			if _, aerr := append(&v4s, ep4); aerr != nil {
				return nil, nil, .Io
			}
		}
	}
	return v6s[:], v4s[:], .None
}

// resolve_endpoints maps host to a bounded, family-interleaved
// endpoint list for port; an IP literal short-circuits DNS. The
// caller frees the slice with allocator. context.temp_allocator is
// left untouched, and running out of memory returns Io.
@(require_results)
resolve_endpoints :: proc(host: string, port: int, allocator := context.allocator) -> ([]net.Endpoint, Dial_Error) {
	if len(host) == 0 || port <= 0 || port > 0xffff {
		return nil, .Invalid
	}
	if address := net.parse_address(host); address != nil {
		endpoints, aerr := make([]net.Endpoint, 1, allocator)
		if aerr != nil || endpoints == nil {
			return nil, .Io
		}
		endpoints[0] = net.Endpoint{address = address, port = port}
		return endpoints, .None
	}
	// Heap-backed: a lookup then costs no memory mapping or page faults.
	arena := runtime.Arena{backing_allocator = runtime.default_allocator(), minimum_block_size = LOOKUP_BLOCK_SIZE}
	defer runtime.arena_destroy(&arena)
	// core:net allocates from context.temp_allocator whatever allocator
	// it is given, so both are redirected for the rest of this call.
	context.allocator = runtime.arena_allocator(&arena)
	context.temp_allocator = context.allocator
	v6s, v4s, lerr := lookup_families(host, port)
	if lerr != .None {
		return nil, lerr
	}
	total := len(v6s) + len(v4s)
	if total == 0 {
		return nil, .Resolve_Failed
	}
	out, aerr := make([]net.Endpoint, min(total, MAX_RACE_ENDPOINTS), allocator)
	if aerr != nil || out == nil {
		return nil, .Io
	}
	written := interleave_endpoints(v6s, v4s, out)
	return out[:written], .None
}

// dial_host resolves host (A and AAAA via core:net) and races the
// resulting addresses per options. On success the returned socket
// is blocking with TCP_NODELAY set. When every attempt fails the
// error of the last attempt to fail is returned; an overall
// deadline expiry returns Timed_Out, a triggered cancel token
// returns Cancelled, and a name that resolves to nothing returns
// Resolve_Failed.
@(require_results)
dial_host :: proc(host: string, port: int, options: Dial_Options, allocator := context.allocator) -> (socket: net.TCP_Socket, err: Dial_Error) {
	endpoints, rerr := resolve_endpoints(host, port, allocator)
	if rerr != .None {
		return {}, rerr
	}
	defer delete(endpoints, allocator)
	return dial_endpoints(endpoints, options)
}

// race_attempt is one in-flight connect. active means the socket
// is owned by the race and still pending; deadline is its
// per-attempt expiry.
race_attempt :: struct {
	sock:     net.TCP_Socket,
	active:   bool,
	deadline: time.Tick,
}

// race_state carries one dial_endpoints call: the endpoints being
// raced in order, how many attempts have started, and the last
// failure seen (the result when all attempts fail).
race_state :: struct {
	endpoints:       []net.Endpoint,
	attempts:        [MAX_RACE_ENDPOINTS]race_attempt,
	started:         int,
	last_err:        Dial_Error,
	next_start:      time.Tick,
	overall_deadline: time.Tick,
	has_overall:     bool,
	opts:            resolved_options,
}

race_now :: proc() -> time.Tick {
	return time.tick_now()
}

// race_expire closes attempts past their per-attempt deadline and
// records Timed_Out for each (the common silent-peer case).
race_expire :: proc(st: ^race_state, now: time.Tick) {
	for i in 0 ..< st.started {
		attempt := &st.attempts[i]
		if !attempt.active {
			continue
		}
		if time.tick_diff(now, attempt.deadline) <= 0 {
			net.close(attempt.sock)
			attempt.active = false
			attempt.sock = {}
			st.last_err = .Timed_Out
		}
	}
}

// race_any_pending reports whether any started attempt is still
// in flight.
race_any_pending :: proc(st: ^race_state) -> bool {
	for i in 0 ..< st.started {
		if st.attempts[i].active {
			return true
		}
	}
	return false
}

// race_start_due starts the next attempt when its stagger (or, in
// sequential mode, an idle race) says one is due. An immediate
// success is reported through winner with has_winner set; an
// immediate failure is recorded in last_err and the attempt slot
// left inactive.
race_start_due :: proc(st: ^race_state, now: time.Tick) -> (winner: net.TCP_Socket, has_winner: bool) {
	if st.started >= len(st.endpoints) {
		return {}, false
	}
	if st.opts.sequential {
		if race_any_pending(st) {
			return {}, false
		}
	} else if st.started > 0 && time.tick_diff(now, st.next_start) < 0 {
		return {}, false
	}
	index := st.started
	st.started += 1
	st.next_start = time.tick_add(now, st.opts.stagger)
	sock, pending, berr := dial_begin(st.endpoints[index])
	if berr != .None {
		st.last_err = berr
		return {}, false
	}
	if !pending {
		return sock, true
	}
	attempt := &st.attempts[index]
	attempt.sock = sock
	attempt.active = true
	attempt.deadline = time.tick_add(now, st.opts.attempt)
	return {}, false
}

// race_slice picks the next wait length: the soonest of the next
// stagger start, the nearest attempt deadline and the overall
// deadline, floored at 1 ms and, while a cancel token is attached,
// capped at 10 ms so cancellation lands promptly.
race_slice :: proc(st: ^race_state, now: time.Tick) -> time.Duration {
	slice: time.Duration = 0
	if !st.opts.sequential && st.started < len(st.endpoints) && st.started > 0 {
		if candidate := time.tick_diff(now, st.next_start); candidate > 0 && (slice == 0 || candidate < slice) {
			slice = candidate
		}
	}
	for i in 0 ..< st.started {
		if st.attempts[i].active {
			if candidate := time.tick_diff(now, st.attempts[i].deadline); candidate > 0 && (slice == 0 || candidate < slice) {
				slice = candidate
			}
		}
	}
	if st.has_overall {
		if candidate := time.tick_diff(now, st.overall_deadline); candidate > 0 && (slice == 0 || candidate < slice) {
			slice = candidate
		}
	}
	if slice < time.Millisecond {
		slice = time.Millisecond
	}
	if st.opts.cancel != nil && slice > 10 * time.Millisecond {
		slice = 10 * time.Millisecond
	}
	return slice
}

// race_close_pending closes every still-pending attempt except
// skip (the winner, -1 for none).
race_close_pending :: proc(st: ^race_state, skip: int) {
	for i in 0 ..< st.started {
		attempt := &st.attempts[i]
		if attempt.active && i != skip {
			net.close(attempt.sock)
		}
		attempt.active = false
		attempt.sock = {}
	}
}

// dial_endpoints races endpoints in the given order (dial_host
// interleaves families; direct callers control the order). At
// most MAX_RACE_ENDPOINTS endpoints are tried. See dial_host for
// the result vocabulary.
@(require_results)
dial_endpoints :: proc(endpoints: []net.Endpoint, options: Dial_Options) -> (socket: net.TCP_Socket, err: Dial_Error) {
	valid: [MAX_RACE_ENDPOINTS]net.Endpoint
	count := 0
	for ep in endpoints {
		if count >= MAX_RACE_ENDPOINTS {
			break
		}
		if endpoint_valid(ep) {
			valid[count] = ep
			count += 1
		}
	}
	if count == 0 {
		return {}, .Invalid
	}
	st: race_state
	st.endpoints = valid[:count]
	st.opts = normalize_options(options)
	st.last_err = .Io
	st.next_start = race_now()
	if st.opts.overall > 0 {
		st.has_overall = true
		st.overall_deadline = time.tick_add(st.next_start, st.opts.overall)
	}
	pending_socks: [MAX_RACE_ENDPOINTS]net.TCP_Socket
	pending_index: [MAX_RACE_ENDPOINTS]int
	for {
		if cancel_token_is_cancelled(st.opts.cancel) {
			race_close_pending(&st, -1)
			return {}, .Cancelled
		}
		now := race_now()
		if st.has_overall && time.tick_diff(now, st.overall_deadline) <= 0 {
			race_close_pending(&st, -1)
			return {}, .Timed_Out
		}
		race_expire(&st, now)
		if winner, has_winner := race_start_due(&st, now); has_winner {
			race_close_pending(&st, -1)
			return winner, .None
		}
		m := 0
		for i in 0 ..< st.started {
			if st.attempts[i].active {
				pending_socks[m] = st.attempts[i].sock
				pending_index[m] = i
				m += 1
			}
		}
		if m == 0 {
			if st.started >= len(st.endpoints) {
				return {}, st.last_err
			}
			continue
		}
		windex, ready, werr := dial_wait_any(pending_socks[:m], race_slice(&st, now))
		if werr != .None {
			race_close_pending(&st, -1)
			return {}, werr
		}
		if !ready || windex < 0 || windex >= m {
			continue
		}
		ai := pending_index[windex]
		attempt := &st.attempts[ai]
		if ferr := dial_finish(attempt.sock); ferr != .None {
			net.close(attempt.sock)
			attempt.active = false
			attempt.sock = {}
			st.last_err = ferr
			continue
		}
		winning := attempt.sock
		race_close_pending(&st, ai)
		return winning, .None
	}
}
