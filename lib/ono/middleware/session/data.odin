package session


import "core:crypto"
import "core:encoding/endian"
import "core:strconv"
import "core:sync"

// data_entry reads one checked key-value record.
@(require_results)
data_entry :: proc(data: []u8, pos: int) -> (next: int, key, value: string, ok: bool) {
	if pos < 0 || pos > len(data) || len(data) - pos < 4 { return 0, "", "", false }
	k, kok := endian.get_u16(data[pos:pos + 2], .Big)
	v, vok := endian.get_u16(data[pos + 2:pos + 4], .Big)
	if !kok || !vok || k == 0 { return 0, "", "", false }
	start := pos + 4
	if int(k) > len(data) - start { return 0, "", "", false }
	end_key := start + int(k)
	if int(v) > len(data) - end_key { return 0, "", "", false }
	end := end_key + int(v)
	return end, string(data[start:end_key]), string(data[end_key:end]), true
}

// data_valid checks the entire serialized sequence.
data_valid :: proc(data: []u8) -> bool {
	pos := 0
	for pos < len(data) {
		next, _, _, ok := data_entry(data, pos)
		if !ok { return false }
		pos = next
	}
	return true
}

// get returns the session value for key, loading the session on first use, and whether it exists.
// Fails: false for a nil request, a destroyed session, no session middleware, or a blocking handler that ended.
// Memory: the value is copied into the request arena when the handler may outlive the request head.
// See: set, remove, destroy, renew
@(require_results)
get :: proc(r: ^Request, key: string) -> (string, bool) {
	if r == nil { return "", false }
	block, locked := block_lock(r)
	if locked && block.loop_done {
		sync.mutex_unlock(&block.mu)
		return "", false
	}
	defer if locked {
		sync.mutex_unlock(&block.mu)
	}
	s := state(r)
	if s == nil || !load(r, s) || s.destroyed { return "", false }
	for pos := 0; pos < s.length; {
		next, name, val, ok := data_entry(s.data[:s.length], pos)
		if !ok { return "", false }
		if name == key {
			if locked && len(val) > 0 {
				buf, err := make([]u8, len(val), r.arena)
				if err != nil { return "", false }
				copy(buf, transmute([]u8)val)
				val = string(buf)
			}
			return val, true
		}
		pos = next
	}
	return "", false
}

// set stores key and val in the session, replacing any old value. It is saved when the answer goes out.
// Fails: false for a nil request, an empty or over-64KiB key or value, a full session, a stream already
// started, or when the session cannot load. Setting after destroy starts a fresh session.
// Memory: key and val are copied into the session buffer. See: get, remove, destroy, renew
@(require_results)
set :: proc(r: ^Request, key, val: string) -> bool {
	if r == nil { return false }
	block, locked := block_lock(r)
	if locked && block.loop_done {
		sync.mutex_unlock(&block.mu)
		return false
	}
	defer if locked {
		sync.mutex_unlock(&block.mu)
	}
	if r._stream_open || len(key) == 0 || len(key) > 65535 || len(val) > 65535 { return false }
	s := state(r)
	if s == nil || !load(r, s) { return false }
	if s.destroyed {
		if s.has_cookie && s.config.config.store != .Cookie {
			s.stale_id = s.id
			s.drop_stale = true
		}
		s.destroyed = false
		s.has_cookie = false
		s.absolute, s.expires = 0, 0
		s.renew = false
		s.extend = false
		s.length = 0
	}
	start, end := -1, -1
	for pos := 0; pos < s.length; {
		next, name, old, ok := data_entry(s.data[:s.length], pos)
		if !ok { return false }
		if name == key {
			if old == val { return true }
			start, end = pos, next
			break
		}
		pos = next
	}
	removed := end - start if start >= 0 else 0
	need := 4 + len(key) + len(val)
	if need > len(s.data) - (s.length - removed) { return false }
	// staged is not cleared: only the written key and value bytes are copied out.
	staged: [COOKIE_LIMIT]u8 = ---
	copy(staged[:], key)
	copy(staged[len(key):], val)
	if start >= 0 {
		copy(s.data[start:], s.data[end:s.length])
		s.length -= removed
	}
	pos := s.length
	if !endian.put_u16(s.data[pos:pos + 2], .Big, u16(len(key))) || !endian.put_u16(s.data[pos + 2:pos + 4], .Big, u16(len(val))) { return false }
	pos += 4
	pos += copy(s.data[pos:], staged[:len(key)])
	pos += copy(s.data[pos:], staged[len(key):len(key) + len(val)])
	s.length, s.dirty = pos, true
	return true
}

// remove deletes key from the session when it exists. It does nothing after a stream started.
// See: get, set, destroy
remove :: proc(r: ^Request, key: string) {
	if r == nil { return }
	block, locked := block_lock(r)
	if locked && block.loop_done {
		sync.mutex_unlock(&block.mu)
		return
	}
	defer if locked {
		sync.mutex_unlock(&block.mu)
	}
	if r._stream_open { return }
	s := state(r)
	if s == nil || !load(r, s) || s.destroyed { return }
	for pos := 0; pos < s.length; {
		next, name, _, ok := data_entry(s.data[:s.length], pos)
		if !ok { return }
		if name == key {
			copy(s.data[pos:], s.data[next:s.length])
			s.length -= next - pos
			s.dirty = true
			return
		}
		pos = next
	}
}

// destroy clears the session data and expires its cookie when the answer goes out.
// See: remove, renew, set (set after destroy starts a fresh session)
destroy :: proc(r: ^Request) {
	if r == nil { return }
	block, locked := block_lock(r)
	if locked && block.loop_done {
		sync.mutex_unlock(&block.mu)
		return
	}
	defer if locked {
		sync.mutex_unlock(&block.mu)
	}
	if r._stream_open { return }
	s := state(r)
	if s == nil || !load(r, s) { return }
	s.length, s.destroyed, s.dirty = 0, true, true
}

// renew gives the session a fresh identifier on the next save, keeping its data.
// See: destroy, set
renew :: proc(r: ^Request) {
	if r == nil { return }
	block, locked := block_lock(r)
	if locked && block.loop_done {
		sync.mutex_unlock(&block.mu)
		return
	}
	defer if locked {
		sync.mutex_unlock(&block.mu)
	}
	if r._stream_open { return }
	s := state(r)
	if s == nil || !load(r, s) || s.destroyed { return }
	s.renew, s.dirty = true, true
}

// answer saves a changed session before an ordinary response.
answer :: proc(r: ^Request, res: ^Res, data: rawptr) {
	s := (^Request_State)(data)
	if s.config.config.store == .Redis {
		redis_answer(r, res, s)
		return
	}
	if !save(r, s) { res^ = Http_Error{status = 500, message = "session save failed"} }
}

// save commits changes and places the cookie in the response headers.
@(require_results)
save :: proc(r: ^Request, s: ^Request_State) -> bool {
	block, locked := block_lock(r)
	defer if locked {
		sync.mutex_unlock(&block.mu)
	}
	if s.failed { return false }
	if !s.loaded || (!s.dirty && !s.extend) { return true }
	cfg := s.config.config
	if cfg.store == .Redis {
		// A synchronous save (stream_begin) cannot wait for Redis: under Refuse the
		// stream is refused so the error answer goes through the async store, under
		// Go_On it starts without a session cookie.
		return cfg.redis != nil && cfg.redis.on_failure == .Go_On
	}
	if s.destroyed {
		if cfg.store == .Memory {
			// plain is not cleared: memory_get writes and returns the bytes read.
			plain: [COOKIE_LIMIT]u8 = ---
			restore_len, restore_ok := 0, false
			if s.has_cookie {
				now := now()
				if got, found := memory_get(&s.config.store, &s.id, now, plain[:]); found {
					restore_len, restore_ok = got, true
				}
				memory_delete(&s.config.store, &s.id)
			}
			if !append_cookie(r, cfg, "", -1) {
				if restore_ok {
					_ = memory_put(&s.config.store, &s.id, s.expires, now(), plain[:restore_len])
				}
				return false
			}
			if s.drop_stale {
				memory_delete(&s.config.store, &s.stale_id)
				s.drop_stale = false
			}
		} else if !append_cookie(r, cfg, "", -1) {
			return false
		}
		s.dirty = false
		return true
	}
	now := now()
	if !s.has_cookie {
		s.absolute = now + u64(cfg.lifetime_seconds)
		if s.absolute < now { return false }
	}
	if s.absolute <= now { return false }
	expires := s.absolute
	if cfg.idle_seconds > 0 {
		idle_end := now + u64(cfg.idle_seconds)
		if idle_end < now { return false }
		expires = min(expires, idle_end)
	}
	// plain and encoded are not cleared: only the bytes written into them are read.
	plain: [COOKIE_LIMIT]u8 = ---
	if !endian.put_u64(plain[:8], .Big, s.absolute) || !endian.put_u64(plain[8:16], .Big, expires) { return false }
	payload_len := 16
	old_id := s.id
	if cfg.store == .Memory {
		if !s.has_cookie || s.renew {
			// crypto.rand_bytes reads the OS secure source; a 256-bit id makes collisions
			// negligibly probable across sessions.
			crypto.rand_bytes(s.id[:])
		}
		payload_len += copy(plain[payload_len:], s.id[:])
	} else {
		payload_len += copy(plain[payload_len:], s.data[:s.length])
	}
	encoded: [COOKIE_LIMIT]u8 = ---
	n, ok := cookie_seal(cfg.cookie_name, s.config.keys[0], expires, plain[:payload_len], encoded[:])
	if !ok { return false }
	if cfg.store == .Memory {
		restore_len := 0
		restore_ok := false
		if s.has_cookie && !s.renew {
			if got, found := memory_get(&s.config.store, &s.id, now, plain[:]); found {
				restore_len, restore_ok = got, true
			}
		}
		if !memory_put(&s.config.store, &s.id, expires, now, s.data[:s.length], !s.has_cookie || s.renew, s.has_cookie && !s.renew) {
			return false
		}
		if !append_cookie(r, cfg, string(encoded[:n]), int(expires - now)) {
			if !s.has_cookie || s.renew {
				memory_delete(&s.config.store, &s.id)
			} else if restore_ok {
				_ = memory_put(&s.config.store, &s.id, s.expires, now, plain[:restore_len])
			} else {
				memory_delete(&s.config.store, &s.id)
			}
			return false
		}
		if s.has_cookie && s.renew { memory_delete(&s.config.store, &old_id) }
		if s.drop_stale {
			memory_delete(&s.config.store, &s.stale_id)
			s.drop_stale = false
		}
	} else if !append_cookie(r, cfg, string(encoded[:n]), int(expires - now)) {
		return false
	}
	s.has_cookie, s.renew, s.dirty, s.expires = true, false, false, expires
	return true
}

// append_cookie builds a checked cookie in one allocation.
@(require_results)
append_cookie :: proc(r: ^Request, cfg: Config, val: string, max_age: int) -> bool {
	number: [24]u8
	age := "0" if max_age < 0 else strconv.write_int(number[:], i64(max_age), 10)
	need := len(cfg.cookie_name) + 1 + len(val) + len("; Path=") + len(cfg.path) + len("; Max-Age=") + len(age) + len("; HttpOnly; SameSite=") + len(cfg.same_site)
	if cfg.domain != "" { need += len("; Domain=") + len(cfg.domain) }
	if !cfg.insecure { need += len("; Secure") }
	if need > COOKIE_LIMIT { return false }
	buf, err := make([]u8, need, r.arena)
	if err != nil { return false }
	n := copy(buf, cfg.cookie_name)
	n += copy(buf[n:], "=")
	n += copy(buf[n:], val)
	n += copy(buf[n:], "; Path=")
	n += copy(buf[n:], cfg.path)
	if cfg.domain != "" {
		n += copy(buf[n:], "; Domain=")
		n += copy(buf[n:], cfg.domain)
	}
	n += copy(buf[n:], "; Max-Age=")
	n += copy(buf[n:], age)
	n += copy(buf[n:], "; HttpOnly")
	if !cfg.insecure { n += copy(buf[n:], "; Secure") }
	n += copy(buf[n:], "; SameSite=")
	n += copy(buf[n:], cfg.same_site)
	return resp_header_append(r, Resp_Header{name = "Set-Cookie", value = string(buf[:n])})
}
