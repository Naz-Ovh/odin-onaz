package session

import "core:crypto"
import "core:encoding/endian"
import "core:strconv"
import "core:sync"
import redis "onaz:db/redis"
import rstore "onaz:ono/middleware/redis_store"

// REDIS_VALUE_VERSION is the version byte at the start of every stored session value.
REDIS_VALUE_VERSION :: 1

// REDIS_RENEW_SCRIPT sets the new key and deletes the old one in one atomic step.
REDIS_RENEW_SCRIPT :: "redis.call('SET', KEYS[2], ARGV[1], 'EX', ARGV[2]); redis.call('DEL', KEYS[1]); return 1"

// hex_digit returns one lowercase hex digit.
@(private, require_results)
hex_digit :: #force_inline proc(v: u8) -> u8 {
	return '0' + v if v < 10 else 'a' + v - 10
}

// redis_mark_empty makes s a loaded empty session with no cookie identity.
@(private)
redis_mark_empty :: proc(s: ^Request_State) {
	s.loaded = true
	s.length = 0
	s.id = {}
	s.absolute, s.expires = 0, 0
	s.has_cookie = false
	s.dirty = false
	s.extend = false
	s.destroyed = false
	s.renew = false
	s.resume_refused = false
}

// redis_value_parse validates one stored value and copies its data into s. The peeked
// cookie expiries stay authoritative: an expiry-only refresh extends the key TTL without
// rewriting the value, so the cookie may carry the newer expiry.
@(private, require_results)
redis_value_parse :: proc(s: ^Request_State, val: []u8, now: u64) -> bool {
	if len(val) < 17 || val[0] != REDIS_VALUE_VERSION {
		return false
	}
	absolute, aok := endian.get_u64(val[1:9], .Big)
	expires, eok := endian.get_u64(val[9:17], .Big)
	if !aok || !eok || absolute != s.absolute || expires > absolute {
		return false
	}
	if s.absolute <= now || s.expires <= now || s.expires > s.absolute {
		return false
	}
	data := val[17:]
	if len(data) > len(s.data) || !data_valid(data) {
		return false
	}
	s.length = copy(s.data, data)
	s.has_cookie = true
	window := s.config.config.idle_seconds
	if window == 0 {
		window = s.config.config.lifetime_seconds
	}
	if s.expires-now <= u64(window/2) && s.expires < s.absolute {
		s.extend = true
	}
	return true
}

// redis_value_build encodes the wire value of s in the request arena.
@(private, require_results)
redis_value_build :: proc(r: ^Request, s: ^Request_State, expires: u64) -> ([]u8, bool) {
	buf, err := make([]u8, 17+s.length, r.arena)
	if err != nil {
		return nil, false
	}
	buf[0] = REDIS_VALUE_VERSION
	if !endian.put_u64(buf[1:9], .Big, s.absolute) || !endian.put_u64(buf[9:17], .Big, expires) {
		return nil, false
	}
	copy(buf[17:], s.data[:s.length])
	return buf, true
}

// redis_begin_load starts the async load of the peeked cookie. Handled false means the
// caller continues the chain synchronously with the empty session Go_On left behind.
@(private, require_results)
redis_begin_load :: proc(r: ^Request, s: ^Request_State) -> (res: Res, handled: bool) {
	buf, err := make([]u8, s.config.limit, r.arena)
	if err != nil {
		return redis_load_unavailable(s)
	}
	s.data = buf
	client := redis_client(r, s)
	s.late = late_bridge(r)
	if client == nil || s.late == nil {
		return redis_load_unavailable(s)
	}
	hold, ok := s.late.reserve(r, 0)
	if !ok {
		return redis_load_unavailable(s)
	}
	s.hold = hold
	s.action = .Load
	set_late_cancel(hold, redis_cancel, s)
	key, kok := redis_key(r, &s.id)
	if !kok || !rstore.command_send(client, &s.cmd, []string{"GET", key}, redis_load_done, s) {
		set_late_cancel(hold, nil, nil)
		return redis_load_unavailable(s)
	}
	return Later{}, true
}

// redis_load_unavailable applies the failure rule when no load command could start.
@(private, require_results)
redis_load_unavailable :: proc(s: ^Request_State) -> (Res, bool) {
	if s.config.config.redis.on_failure == .Refuse {
		return Http_Error{status = 503, message = "Service Unavailable"}, true
	}
	redis_mark_empty(s)
	return nil, false
}

// redis_cancel cancels the pending Redis command of one request state.
@(private)
redis_cancel :: proc(data: rawptr) {
	s := cast(^Request_State)data
	if s != nil {
		rstore.command_cancel(&s.cmd)
	}
}

// redis_load_done finishes an async load and resumes the chain.
@(private)
redis_load_done :: proc(cmd: ^rstore.Command, result: rstore.Result, reply: ^redis.Owned_Reply, user_data: rawptr) {
	_ = cmd
	s := cast(^Request_State)user_data
	set_late_cancel(s.hold, nil, nil)
	s.loaded = true
	refused := false
	if result == .Ok {
		val, err := redis.reply_string(reply.reply)
		if err == .None {
			if !redis_value_parse(s, transmute([]u8)val, now()) {
				redis_mark_empty(s)
			}
		} else if err == .Nil_Reply {
			redis_mark_empty(s)
		} else {
			refused = true
		}
	} else {
		refused = true
	}
	redis.reply_destroy(reply)
	if refused {
		if s.config.config.redis.on_failure == .Refuse {
			s.resume_refused = true
		} else {
			redis_mark_empty(s)
		}
	}
	_ = s.late.run(s.hold, redis_resume, s)
}

// redis_resume continues the chain after the load, or answers 503 after a refused load.
@(private)
redis_resume :: proc(r: ^Request, data: rawptr) -> Res {
	s := cast(^Request_State)data
	res: Res
	if s.resume_refused {
		res = Http_Error{status = 503, message = "Service Unavailable"}
	} else {
		res = s.late.next(r)
	}
	if _, is_later := res.(Later); !is_later && !r._stream_open {
		if head, ok := value(r, ^Head); ok && head != nil {
			head.top = s.prev_top
		}
	}
	return res
}

// redis_store_fail applies the failure rule to an answer that could not be stored.
@(private)
redis_store_fail :: proc(res: ^Res, s: ^Request_State, unavailable: bool) {
	if s.config.config.redis.on_failure == .Go_On {
		return
	}
	if unavailable {
		res^ = Http_Error{status = 503, message = "Service Unavailable"}
	} else {
		res^ = Http_Error{status = 500, message = "session save failed"}
	}
}

// redis_answer is the on_answer hook body of the Redis store. The block guard is not held
// on entry; it is held while the plan is made and the command is sent.
@(private)
redis_answer :: proc(r: ^Request, res: ^Res, s: ^Request_State) {
	block, locked := block_lock(r)
	defer if locked {
		sync.mutex_unlock(&block.mu)
	}
	if s.failed {
		redis_store_fail(res, s, false)
		return
	}
	if !s.loaded || (!s.dirty && !s.extend) {
		return
	}
	if s.destroyed {
		redis_answer_destroy(r, res, s)
		return
	}
	cfg := s.config.config
	now := now()
	if !s.has_cookie {
		s.absolute = now + u64(cfg.lifetime_seconds)
		if s.absolute < now {
			redis_store_fail(res, s, false)
			return
		}
	}
	if s.absolute <= now {
		redis_store_fail(res, s, false)
		return
	}
	expires := s.absolute
	if cfg.idle_seconds > 0 {
		idle_end := now + u64(cfg.idle_seconds)
		if idle_end < now {
			redis_store_fail(res, s, false)
			return
		}
		expires = min(expires, idle_end)
	}
	action: Redis_Action
	delete_old := [32]u8{}
	has_delete_old := false
	if s.drop_stale {
		delete_old = s.stale_id
		has_delete_old = true
	} else if s.renew && s.has_cookie {
		delete_old = s.id
		has_delete_old = true
	}
	switch {
	case !s.dirty:
		action = .Expire
	case has_delete_old:
		action = .Renew
	case !s.has_cookie:
		action = .Set_New
	case:
		action = .Set_XX
	}
	client := redis_client(r, s)
	if client == nil {
		redis_store_fail(res, s, true)
		return
	}
	hold, hok := answer_hold(r)
	if !hok {
		redis_store_fail(res, s, true)
		return
	}
	s.hold = hold
	s.action = action
	s.store_expires = expires
	s.has_new_id = action == .Set_New || action == .Renew
	if s.has_new_id {
		crypto.rand_bytes(s.new_id[:])
	}
	set_late_cancel(hold, redis_cancel, s)
	if !redis_send_store(r, s, client, delete_old, has_delete_old, expires, now) {
		set_late_cancel(hold, nil, nil)
		redis_store_fail(res, s, false)
	}
}

// redis_send_store sends the planned store command. Returns false when nothing was taken.
@(private, require_results)
redis_send_store :: proc(
	r: ^Request,
	s: ^Request_State,
	client: ^rstore.Client,
	delete_old: [32]u8,
	has_delete_old: bool,
	expires: u64,
	now: u64,
) -> bool {
	key, kok := redis_key(r, &s.id)
	ttl_buf: [24]u8
	ttl := redis_ttl(ttl_buf[:], expires, now)
	if s.action == .Expire {
		if !kok {
			return false
		}
		return rstore.command_send(client, &s.cmd, []string{"EXPIRE", key, ttl}, redis_store_done, s)
	}
	val, vok := redis_value_build(r, s, expires)
	if !vok {
		return false
	}
	switch s.action {
	case .Set_New:
		new_key, nkok := redis_key(r, &s.new_id)
		if !nkok {
			return false
		}
		return rstore.command_send(client, &s.cmd, []string{"SET", new_key, string(val), "EX", ttl}, redis_store_done, s)
	case .Set_XX:
		if !kok {
			return false
		}
		return rstore.command_send(client, &s.cmd, []string{"SET", key, string(val), "EX", ttl, "XX"}, redis_store_done, s)
	case .Renew:
		if !has_delete_old {
			return false
		}
		old_id := delete_old
		old_key, ook := redis_key(r, &old_id)
		new_key, nkok := redis_key(r, &s.new_id)
		if !ook || !nkok {
			return false
		}
		return rstore.command_send(client, &s.cmd, []string{"EVAL", REDIS_RENEW_SCRIPT, "2", old_key, new_key, string(val), ttl}, redis_store_done, s, 3, 2)
	case .Expire, .Del, .Load, .None:
		return false
	}
	return false
}

// redis_answer_destroy stores a destruction: DEL every key the session ever had.
@(private)
redis_answer_destroy :: proc(r: ^Request, res: ^Res, s: ^Request_State) {
	cfg := s.config.config
	args: [3]string
	count := 1
	args[0] = "DEL"
	if s.has_cookie {
		key, kok := redis_key(r, &s.id)
		if !kok {
			redis_store_fail(res, s, false)
			return
		}
		args[count] = key
		count += 1
	}
	if s.drop_stale {
		key, kok := redis_key(r, &s.stale_id)
		if !kok {
			redis_store_fail(res, s, false)
			return
		}
		args[count] = key
		count += 1
	}
	if count == 1 {
		if !append_cookie(r, cfg, "", -1) {
			redis_store_fail(res, s, false)
			return
		}
		s.dirty = false
		return
	}
	client := redis_client(r, s)
	if client == nil {
		redis_store_fail(res, s, true)
		return
	}
	hold, hok := answer_hold(r)
	if !hok {
		redis_store_fail(res, s, true)
		return
	}
	s.hold = hold
	s.action = .Del
	set_late_cancel(hold, redis_cancel, s)
	if !rstore.command_send(client, &s.cmd, args[:count], redis_store_done, s, 1, count - 1) {
		set_late_cancel(hold, nil, nil)
		redis_store_fail(res, s, false)
	}
}

// redis_ttl writes the seconds until expires into buf and returns the text. The text is
// only borrowed until the command is encoded, which happens inside command_send.
@(private, require_results)
redis_ttl :: proc(buf: []u8, expires: u64, now: u64) -> string {
	ttl := expires - now
	if ttl == 0 {
		ttl = 1
	}
	return strconv.write_int(buf, i64(ttl), 10)
}

// redis_reply_verdict tells whether a store reply is success, gone, or wrong.
@(private, require_results)
redis_reply_verdict :: proc(s: ^Request_State, reply: ^redis.Owned_Reply) -> (ok: bool, gone: bool) {
	switch s.action {
	case .Set_New:
		return redis.reply_status_error(reply.reply) == .None, false
	case .Set_XX:
		err := redis.reply_status_error(reply.reply)
		return err == .None, err == .Nil_Reply
	case .Renew:
		v, err := redis.reply_integer(reply.reply)
		return err == .None && v >= 1, false
	case .Expire:
		v, err := redis.reply_integer(reply.reply)
		if err == .None && v == 1 {
			return true, false
		}
		return false, err == .None && v == 0
	case .Del:
		v, err := redis.reply_integer(reply.reply)
		return err == .None && v >= 0, false
	case .Load, .None:
		return false, false
	}
	return false, false
}

// redis_seal_cookie appends the session cookie for id with the given expiries.
@(private, require_results)
redis_seal_cookie :: proc(r: ^Request, s: ^Request_State, id: ^[32]u8, expires: u64) -> bool {
	now := now()
	if expires <= now {
		return false
	}
	plain: [48]u8
	if !endian.put_u64(plain[:8], .Big, s.absolute) || !endian.put_u64(plain[8:16], .Big, expires) {
		return false
	}
	copy(plain[16:], id[:])
	encoded: [COOKIE_LIMIT]u8 = ---
	cfg := s.config.config
	n, ok := cookie_seal(cfg.cookie_name, s.config.keys[0], expires, plain[:], encoded[:])
	if !ok {
		return false
	}
	return append_cookie(r, cfg, string(encoded[:n]), int(expires-now))
}

// redis_store_done finishes a store command: cookie and flags on success, then release.
@(private)
redis_store_done :: proc(cmd: ^rstore.Command, result: rstore.Result, reply: ^redis.Owned_Reply, user_data: rawptr) {
	_ = cmd
	s := cast(^Request_State)user_data
	set_late_cancel(s.hold, nil, nil)
	ok, gone := false, false
	if result == .Ok {
		ok, gone = redis_reply_verdict(s, reply)
	}
	redis.reply_destroy(reply)
	stored := ok || gone
	if ok {
		stored = redis_store_apply(held_request(s.hold), s)
	}
	if !stored && s.config.config.redis.on_failure == .Refuse {
		_ = answer_replace(s.hold, Http_Error{status = 503, message = "Service Unavailable"})
	} else {
		_ = answer_release(s.hold)
	}
}

// redis_store_apply writes the cookie of a stored session and settles the request state. A
// blocking handler that ran out of time may still use the session, so the block guard is held.
@(private, require_results)
redis_store_apply :: proc(r: ^Request, s: ^Request_State) -> bool {
	block, locked := block_lock(r)
	defer if locked {
		sync.mutex_unlock(&block.mu)
	}
	cookie_ok := true
	if r != nil {
		cfg := s.config.config
		switch s.action {
		case .Del:
			cookie_ok = append_cookie(r, cfg, "", -1)
		case .Expire:
			cookie_ok = redis_seal_cookie(r, s, &s.id, s.store_expires)
		case .Set_New, .Renew:
			cookie_ok = redis_seal_cookie(r, s, &s.new_id, s.store_expires)
		case .Set_XX:
			cookie_ok = redis_seal_cookie(r, s, &s.id, s.store_expires)
		case .Load, .None:
			cookie_ok = false
		}
	}
	if s.has_new_id {
		s.id = s.new_id
	}
	if s.action == .Del {
		s.has_cookie = false
		s.id = {}
		s.destroyed = false
	} else {
		s.has_cookie = true
		s.expires = s.store_expires
	}
	s.dirty = false
	s.extend = false
	s.renew = false
	s.drop_stale = false
	s.has_new_id = false
	return cookie_ok
}
