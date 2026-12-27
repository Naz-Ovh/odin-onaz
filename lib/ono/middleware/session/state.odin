package session

import "core:encoding/endian"
import "core:mem"
import "core:time"
import rstore "onaz:ono/middleware/redis_store"

// Internal: the prepared state of the session middleware: settings, keys and the memory store.
Data :: struct {
	config:    Config,
	keys:      [][32]u8,
	store:     Memory,
	limit:     int,
	loop_slot: int,
}

// Redis_Action names the one Redis command a request state waits for.
Redis_Action :: enum u8 {
	None,
	Load,
	Set_New,
	Set_XX,
	Renew,
	Expire,
	Del,
}

// Internal: one session's state within one request, loaded on first use and saved by the answer hook.
Request_State :: struct {
	hook:          Hook_Node,
	config:        ^Data,
	data:          []u8,
	length:        int,
	id:            [32]u8,
	stale_id:      [32]u8,
	new_id:        [32]u8,
	absolute:      u64,
	expires:       u64,
	store_expires: u64,
	cmd:           rstore.Command,
	hold:          Answer_Hold,
	late:          ^Late_Bridge,
	action:        Redis_Action,
	prev_top:      ^Request_State,
	next_all:      ^Request_State,
	loaded:        bool,
	failed:        bool,
	dirty:         bool,
	extend:        bool,
	destroyed:     bool,
	renew:         bool,
	has_cookie:    bool,
	drop_stale:    bool,
	has_new_id:    bool,
	resume_refused: bool,
}

// Internal: the request value holding the session states of nested session middleware.
Head :: struct {
	top: ^Request_State,
	all: ^Request_State,
}

// Internal: the per-loop sweep cursors of the memory store.
Loop_State :: struct {
	cursors: [MEMORY_SHARDS]int,
}

// Redis_Loop_State is the per-loop state of the Redis store: its client and allocator.
Redis_Loop_State :: struct {
	client:    ^rstore.Client,
	allocator: mem.Allocator,
}

// Internal: the innermost session state of r, or nil when this request has none.
state :: proc(r: ^Request) -> ^Request_State {
	head, ok := value(r, ^Head)
	if !ok || head == nil {
		return nil
	}
	return head.top
}

// Internal: saves every session of r before a stream starts. True also when r has no session.
stream_begin :: proc(r: ^Request) -> bool {
	head, ok := value(r, ^Head)
	if !ok || head == nil {
		return true
	}
	for s := head.all; s != nil; s = s.next_all {
		if !save(r, s) {
			return false
		}
	}
	return true
}

// Internal: the current Unix time in seconds, never negative.
now :: proc() -> u64 {
	return u64(max(time.time_to_unix(time.now()), 0))
}

// Internal: the value of cookie name in r, and whether exactly one such cookie exists.
cookie_value :: proc(r: ^Request, name: string) -> (string, bool) {
	result := ""
	count := 0
	for h in r.req_headers {
		if !eq_ci_ascii(h.name, "Cookie") {
			continue
		}
		s := h.value
		for len(s) > 0 {
			end := 0
			for end < len(s) && s[end] != ';' {
				end += 1
			}
			part := trim_ows(s[:end])
			sep := 0
			for sep < len(part) && part[sep] != '=' {
				sep += 1
			}
			if sep < len(part) && trim_ows(part[:sep]) == name {
				count += 1
				result = part[sep + 1:]
			}
			if end == len(s) {
				break
			}
			s = s[end + 1:]
		}
	}
	return result, count == 1
}

// Internal: loads the session of s once into its arena buffer. False when the buffer fails.
load :: proc(r: ^Request, s: ^Request_State) -> bool {
	if s.loaded {
		return s.data != nil
	}
	s.loaded = true
	buf, err := make([]u8, s.config.limit, r.arena)
	if err != nil {
		s.failed = true
		return false
	}
	s.data = buf
	encoded, found := cookie_value(r, s.config.config.cookie_name)
	if !found {
		return true
	}
	now := now()
	// Only the len(cipher) bytes written by cookie_open are read.
	plain: [COOKIE_LIMIT]u8 = ---
	n, ok := cookie_open(s.config.config.cookie_name, encoded, s.config.keys, now, plain[:])
	if !ok || n < 16 {
		return true
	}
	absolute, aok := endian.get_u64(plain[:8], .Big)
	expires, eok := endian.get_u64(plain[8:16], .Big)
	if !aok || !eok || absolute <= now || expires <= now || expires > absolute {
		return true
	}
	content := plain[16:n]
	if s.config.config.store == .Redis {
		// The async load in run fills the data before the chain continues. Reaching this
		// point with a valid cookie means no load could run (no server loop), so the
		// session data is unavailable rather than empty.
		if len(content) == len(s.id) {
			s.failed = true
			return false
		}
		return true
	}
	if s.config.config.store == .Memory {
		if len(content) != len(s.id) {
			return true
		}
		copy(s.id[:], content)
		s.length, ok = memory_get(&s.config.store, &s.id, now, s.data)
		if !ok {
			s.length = 0
			return true
		}
	} else {
		if len(content) > len(s.data) {
			return true
		}
		s.length = copy(s.data, content)
	}
	if !data_valid(s.data[:s.length]) {
		s.length = 0
		return true
	}
	s.absolute, s.expires, s.has_cookie = absolute, expires, true
	window := s.config.config.idle_seconds
	if window == 0 {
		window = s.config.config.lifetime_seconds
	}
	if expires - now <= u64(window / 2) && expires < absolute {
		if s.config.config.store == .Redis {
			s.extend = true
		} else {
			s.dirty = true
		}
	}
	return true
}
