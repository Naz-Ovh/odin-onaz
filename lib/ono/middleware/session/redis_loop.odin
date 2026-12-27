package session

import "core:crypto/sha2"
import "core:encoding/endian"
import "core:mem"
import "onaz:net/loop"
import rstore "onaz:ono/middleware/redis_store"

// redis_loop_make makes the Redis client holder of one loop.
@(private)
redis_loop_make :: proc(data: rawptr, allocator: mem.Allocator) -> rawptr {
	_ = data
	state, err := new(Redis_Loop_State, allocator)
	if err != nil {
		return nil
	}
	state.allocator = allocator
	return state
}

// redis_loop_start creates the client of one loop at startup.
@(private)
redis_loop_start :: proc(data: rawptr, state: rawptr, lp: ^loop.Loop) -> loop.Error {
	d := (^Data)(data)
	st := (^Redis_Loop_State)(state)
	client, ok := rstore.client_create(d.config.redis, lp, st.allocator)
	if !ok {
		return .Allocation
	}
	st.client = client
	return .None
}

// redis_loop_destroy ends the client of one loop while the loop is still alive.
@(private)
redis_loop_destroy :: proc(data, state: rawptr, allocator: mem.Allocator) {
	_ = data
	st := (^Redis_Loop_State)(state)
	if st == nil {
		return
	}
	if st.client != nil {
		rstore.client_destroy(st.client)
		st.client = nil
	}
	free(st, allocator)
}

// redis_client returns the Redis client of the loop that owns r, or nil.
@(private, require_results)
redis_client :: proc(r: ^Request, s: ^Request_State) -> ^rstore.Client {
	if r == nil || r._loops == nil || s == nil || s.config == nil || s.config.loop_slot < 0 {
		return nil
	}
	st := cast(^Redis_Loop_State)loop_state(r, s.config.loop_slot)
	if st == nil {
		return nil
	}
	return st.client
}

// redis_peek reads the id and expiries of a valid session cookie without asking Redis.
@(private, require_results)
redis_peek :: proc(r: ^Request, s: ^Request_State) -> bool {
	cfg := s.config.config
	encoded, found := cookie_value(r, cfg.cookie_name)
	if !found || len(encoded) == 0 || len(encoded) > COOKIE_LIMIT-len(cfg.cookie_name)-1 {
		return false
	}
	for ch in transmute([]u8)encoded {
		if !base64url_char(ch) {
			return false
		}
	}
	now := now()
	// plain is not cleared: only the bytes cookie_open wrote are read.
	plain: [COOKIE_LIMIT]u8 = ---
	n, ok := cookie_open(cfg.cookie_name, encoded, s.config.keys, now, plain[:])
	if !ok || n != 16+len(s.id) {
		return false
	}
	absolute, aok := endian.get_u64(plain[:8], .Big)
	expires, eok := endian.get_u64(plain[8:16], .Big)
	if !aok || !eok || absolute <= now || expires <= now || expires > absolute {
		return false
	}
	copy(s.id[:], plain[16:16+len(s.id)])
	s.absolute, s.expires = absolute, expires
	return true
}

// base64url_char tells whether ch belongs to the unpadded base64url alphabet.
@(private, require_results)
base64url_char :: #force_inline proc(ch: u8) -> bool {
	return ch >= 'A' && ch <= 'Z' || ch >= 'a' && ch <= 'z' || ch >= '0' && ch <= '9' || ch == '-' || ch == '_'
}

// redis_key builds the Redis key of one id: "session:" plus the hex SHA-256 of the id.
@(private, require_results)
redis_key :: proc(r: ^Request, id: ^[32]u8) -> (string, bool) {
	digest: [32]u8
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, id[:])
	sha2.final(&ctx, digest[:])
	buf, err := make([]u8, 8+2*len(digest), r.arena)
	if err != nil {
		return "", false
	}
	n := copy(buf, "session:")
	for b in digest {
		buf[n] = hex_digit(b >> 4)
		buf[n + 1] = hex_digit(b & 15)
		n += 2
	}
	return string(buf), true
}
