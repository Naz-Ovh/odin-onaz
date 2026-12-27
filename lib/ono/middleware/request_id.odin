package middleware


import "core:crypto"
import "core:mem"
import "core:strings"

// Request_Id configures per-request IDs: one ID in the request and answer header, read with
// request_id(c). The zero value generates 32 lower-case hex digits under X-Request-Id.
Request_Id :: struct {
	header:         string, // Request and response header name. Empty = "X-Request-Id". A bad token is an app_error.
	trust_incoming: bool, // Accept an incoming ID of 1 to 128 bytes of [A-Za-z0-9._-]. False always generates.
	generate:       proc(r: ^Request, buf: []u8) -> string, // Makes the ID into buf (128 bytes, arena). Nil uses the built-in generator.
	skip:           Skip, // Leaves the request untouched when true. Nil never skips.
}

// REQUEST_ID_DEFAULT_HEADER is the header name used when the config leaves it empty.
REQUEST_ID_DEFAULT_HEADER :: "X-Request-Id"

// REQUEST_ID_MAX_BYTES is the longest incoming ID that is believed, and the buffer for generated IDs.
@(private)
REQUEST_ID_MAX_BYTES :: 128

// Internal: one loop's request ID generator, aligned to a cache line.
@(private)
Request_Id_State :: struct #align(64) {
	seed0:   u64,
	seed1:   u64,
	counter: u64,
	_pad:    [40]u8,
}

#assert(size_of(Request_Id_State) == 64)

@(private)
Request_Id_Data :: struct {
	header:         string,
	trust_incoming: bool,
	generate:       proc(r: ^Request, buf: []u8) -> string,
	skip:           Skip,
	loop_slot:      int,
}

// request_id returns the ID that the middleware gave this request, or an empty string.

// request_id_prepare checks the header name and registers the per-loop generator.
request_id_prepare :: proc(cfg: Request_Id, env: ^Prepare_Env) -> Prepared {
	d, p := prepared_new(env, Request_Id_Data)
	if d == nil {
		return p
	}
	header := cfg.header if len(cfg.header) > 0 else REQUEST_ID_DEFAULT_HEADER
	for ch in transmute([]u8)header {
		if !header_token_char(ch) {
			return Prepared{problem = "the request id header name is not a header token"}
		}
	}
	copy_header, cerr := strings.clone(header, env.allocator)
	if cerr != nil {
		return Prepared{problem = "out of memory"}
	}
	d.header = copy_header
	d.trust_incoming = cfg.trust_incoming
	d.generate = cfg.generate
	d.skip = cfg.skip
	d.loop_slot = -1
	slot, ok := loop_part_add(env, d, Loop_Part{
		make = request_id_make,
		destroy = request_id_destroy,
	})
	if !ok {
		return Prepared{problem = "out of memory"}
	}
	d.loop_slot = slot
	return Prepared{data = d}
}

@(private)
request_id_make :: proc(data: rawptr, allocator: mem.Allocator) -> rawptr {
	_ = data
	state, err := new(Request_Id_State, allocator)
	if err != nil {
		return nil
	}
	state^ = {}
	seed_bytes: [16]u8
	crypto.rand_bytes(seed_bytes[:])
	for j in 0 ..< 8 {
		state.seed0 |= u64(seed_bytes[j]) << u64(j * 8)
		state.seed1 |= u64(seed_bytes[j + 8]) << u64(j * 8)
	}
	return state
}

@(private)
request_id_destroy :: proc(data, state: rawptr, allocator: mem.Allocator) {
	_ = data
	free(state, allocator)
}

@(private)
request_id_incoming_ok :: proc(value: string) -> bool {
	if len(value) == 0 || len(value) > REQUEST_ID_MAX_BYTES {
		return false
	}
	for ch in transmute([]u8)value {
		switch ch {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '.', '_', '-':
		case:
			return false
		}
	}
	return true
}

@(private)
request_id_mix :: #force_inline proc(x: u64) -> u64 {
	v := x
	v ~= v >> 30
	v *= 0xbf58476d1ce4e5b9
	v ~= v >> 27
	v *= 0x94d049bb133111eb
	v ~= v >> 31
	return v
}

@(private)
request_id_next :: proc(state: ^Request_Id_State, buf: []u8) -> string {
	state.counter += 1
	c := state.counter
	a := request_id_mix(c + state.seed0)
	b := request_id_mix(c + state.seed1)
	digits := "0123456789abcdef"
	for i in 0 ..< 16 {
		shift := u64((15 - i) * 4)
		buf[i] = digits[(a >> shift) & 0xf]
		buf[16 + i] = digits[(b >> shift) & 0xf]
	}
	return string(buf[:32])
}

// request_id_run gives the request an ID and sets the answer header before the chain runs.
request_id_run :: #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	d := (^Request_Id_Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	id := ""
	if d.trust_incoming {
		incoming := req_header(c, d.header)
		if request_id_incoming_ok(incoming) {
			copied, err := make([]u8, len(incoming), c.arena)
			if err == nil {
				copy(copied, transmute([]u8)incoming)
				id = string(copied)
			}
		}
	}
	if len(id) == 0 && d.generate != nil {
		buf, buf_err := make([]u8, REQUEST_ID_MAX_BYTES, c.arena)
		if buf_err == nil {
			got := d.generate(c, buf)
			if len(got) > 0 {
				copied, err := make([]u8, len(got), c.arena)
				if err == nil {
					copy(copied, transmute([]u8)got)
					id = string(copied)
				}
			}
		}
	}
	if len(id) == 0 && d.generate == nil {
		state := (^Request_Id_State)(loop_state(c, d.loop_slot))
		if state != nil {
			buf, err := make([]u8, 32, c.arena)
			if err == nil {
				id = request_id_next(state, buf)
			}
		}
	}
	if len(id) > 0 {
		c._request_id = id
		_ = header(c, d.header, id)
	}
	return next(c)
}
