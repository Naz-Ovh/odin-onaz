package idempotency

import "core:crypto"
import "core:crypto/sha2"
import "core:encoding/endian"
import "core:mem"
import "core:strconv"
import redis "onaz:db/redis"
import rstore "onaz:ono/middleware/redis_store"

// REDIS_FINGERPRINT_SEED is the fixed fingerprint seed of the Redis store. Every server must
// compute the same fingerprint for the same request, so the random seed of the memory store
// cannot be used here.
REDIS_FINGERPRINT_SEED :: u64(0)

// REDIS_VALUE_VERSION is the version byte at the start of every stored idempotency value.
REDIS_VALUE_VERSION :: 1

// REDIS_KIND_CLAIM marks a value that only holds the claim of a running request.
REDIS_KIND_CLAIM :: 1

// REDIS_KIND_DONE marks a value that holds a finished answer.
REDIS_KIND_DONE :: 2

// REDIS_OWNER_LEN is the size of the random owner token of one claim.
REDIS_OWNER_LEN :: 16

// REDIS_CLAIM_LEN is the size of one claim value: version, kind, owner and fingerprint.
REDIS_CLAIM_LEN :: 2 + REDIS_OWNER_LEN + 8

// REDIS_DONE_HEAD is the size of the head of a finished value before the variable fields.
REDIS_DONE_HEAD :: 14

// REDIS_CLAIM_BASE_SECONDS is the request limit assumed when no Timeout middleware ran yet.
REDIS_CLAIM_BASE_SECONDS :: 30

// REDIS_CLAIM_GRACE_SECONDS is the extra claim time for the store command and clock skew.
REDIS_CLAIM_GRACE_SECONDS :: 60

// REDIS_CLAIM_MAX_SECONDS caps the claim time of one key.
REDIS_CLAIM_MAX_SECONDS :: 86400

// REDIS_VALUE_MAX caps one value read back from untrusted Redis content.
REDIS_VALUE_MAX :: 16 * 1024 * 1024

// REDIS_STORE_SCRIPT stores a finished answer only while the claim still belongs to its owner.
REDIS_STORE_SCRIPT :: "--idem-store\nlocal cur = redis.call('GET', KEYS[1])\nif cur == ARGV[1] then redis.call('SET', KEYS[1], ARGV[2], 'EX', ARGV[3]); return 1 end\nreturn 0"

// REDIS_DELETE_SCRIPT deletes a claim only while it still belongs to its owner.
REDIS_DELETE_SCRIPT :: "--idem-del\nif redis.call('GET', KEYS[1]) == ARGV[1] then return redis.call('DEL', KEYS[1]) end\nreturn 0"

// Redis_Phase names the one Redis command a request waits for.
Redis_Phase :: enum u8 {
	Claim_Set,
	Claim_Get,
	Store,
	Delete,
}

// Redis_Outcome names what a finished claim phase decided.
Redis_Outcome :: enum u8 {
	None,
	New,
	Replay,
	In_Progress,
	Conflict,
	Refused,
	Bypass,
	Cleanup_Error,
}

// Redis_Delete is one claim deletion that outlives its request. It frees itself when it is done.
Redis_Delete :: struct {
	cmd:       rstore.Command,
	allocator: mem.Allocator,
}

// Redis_Req is the hook data of one Redis idempotency request in the request arena.
Redis_Req :: struct {
	d:           ^Data,
	loop_state:  ^Loop,
	client:      ^rstore.Client,
	arena:       mem.Allocator,
	late:        ^Late_Bridge,
	hold:        Answer_Hold,
	cmd:         rstore.Command,
	key:         string,
	claim_val:   []u8,
	done_val:    []u8,
	baseline:    []Resp_Header,
	owner:       [REDIS_OWNER_LEN]u8,
	fingerprint: u64,
	claim_secs:  int,
	attempts:    int,
	phase:       Redis_Phase,
	outcome:     Redis_Outcome,
	replay:      Saved_Response,
	claimed:     bool,
	bypass:      bool,
	done:        bool,
}

// hex_digit returns one lowercase hex digit.
@(private, require_results)
hex_digit :: #force_inline proc(v: u8) -> u8 {
	return '0' + v if v < 10 else 'a' + v - 10
}

// redis_loop_of returns the loop state of r, or nil when there is no server loop.
@(private, require_results)
redis_loop_of :: proc(r: ^Request, d: ^Data) -> ^Loop {
	if r == nil || r._loops == nil || d == nil || d.loop_slot < 0 {
		return nil
	}
	st := loop_state(r, d.loop_slot)
	if st == nil {
		return nil
	}
	return cast(^Loop)st
}

// redis_claim_seconds returns the claim time for r: its Timeout limit when one ran before this
// middleware, else the default late limit, plus a grace for the store command.
@(private, require_results)
redis_claim_seconds :: proc(r: ^Request) -> int {
	base: i64 = REDIS_CLAIM_BASE_SECONDS
	if r != nil && r._timeout != nil && r._timeout.seconds > 0 {
		base = i64(r._timeout.seconds)
	}
	claim := base + REDIS_CLAIM_GRACE_SECONDS
	if claim > REDIS_CLAIM_MAX_SECONDS {
		claim = REDIS_CLAIM_MAX_SECONDS
	}
	if claim < 1 {
		claim = 1
	}
	return int(claim)
}

// redis_idem_key builds the Redis key argument of one idempotency key: "idem:" plus the hex
// SHA-256 of the scope and the key. The key itself never reaches Redis; the store adds its prefix.
@(private, require_results)
redis_idem_key :: proc(r: ^Request, scope, key: string) -> (string, bool) {
	digest: [32]u8
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, transmute([]u8)scope)
	sep: [1]u8
	sha2.update(&ctx, sep[:])
	sha2.update(&ctx, transmute([]u8)key)
	sha2.final(&ctx, digest[:])
	buf, err := make([]u8, 5 + 2 * len(digest), r.arena)
	if err != nil {
		return "", false
	}
	n := copy(buf, "idem:")
	for b in digest {
		buf[n] = hex_digit(b >> 4)
		buf[n + 1] = hex_digit(b & 15)
		n += 2
	}
	return string(buf), true
}

// redis_claim_unavailable applies the failure rule when no claim command could start. Handled
// false means the caller continues the chain at once, as if the key were new.
@(private, require_results)
redis_claim_unavailable :: proc(d: ^Data) -> (Res, bool) {
	if d.redis.on_failure == .Refuse {
		return Http_Error{status = 503, message = "Service Unavailable"}, true
	}
	return nil, false
}

// run_redis_claim claims the key in Redis, or serves the answer that is already there.
@(private)
run_redis_claim :: #force_inline proc(c: ^$C, d: ^Data, scope, key: string, fp: u64, $next: proc(c: ^C) -> Res) -> Res {
	res, handled := redis_claim_begin(c, d, scope, key, fp)
	if handled {
		return res
	}
	return next(c)
}

// redis_claim_begin starts the async claim of one key. Handled false means the caller continues
// the chain synchronously without a claim (the Go_On rule).
@(private, require_results)
redis_claim_begin :: proc(r: ^Request, d: ^Data, scope, key: string, fp: u64) -> (res: Res, handled: bool) {
	lp := redis_loop_of(r, d)
	if lp == nil || lp.client == nil {
		return redis_claim_unavailable(d)
	}
	req, err := new(Redis_Req, r.arena)
	if err != nil {
		return redis_claim_unavailable(d)
	}
	req.d = d
	req.loop_state = lp
	req.client = lp.client
	req.arena = r.arena
	req.fingerprint = fp
	req.claim_secs = redis_claim_seconds(r)
	crypto.rand_bytes(req.owner[:])
	redis_key, kok := redis_idem_key(r, scope, key)
	if !kok {
		return redis_claim_unavailable(d)
	}
	req.key = redis_key
	claim, cerr := make([]u8, REDIS_CLAIM_LEN, r.arena)
	if cerr != nil {
		return redis_claim_unavailable(d)
	}
	claim[0] = REDIS_VALUE_VERSION
	claim[1] = REDIS_KIND_CLAIM
	copy(claim[2:2 + REDIS_OWNER_LEN], req.owner[:])
	if !endian.put_u64(claim[2 + REDIS_OWNER_LEN:], .Big, fp) {
		return redis_claim_unavailable(d)
	}
	req.claim_val = claim
	req.late = late_bridge(r)
	if req.late == nil {
		return redis_claim_unavailable(d)
	}
	hold, hok := req.late.reserve(r, 0)
	if !hok {
		return redis_claim_unavailable(d)
	}
	req.hold = hold
	req.phase = .Claim_Set
	set_late_cancel(hold, redis_req_cancel, req)
	if !redis_send_set(req) {
		set_late_cancel(hold, nil, nil)
		return redis_claim_unavailable(d)
	}
	return Later{}, true
}

// redis_send_set sends the claim command. The caller cleared any earlier cancel callback.
@(private, require_results)
redis_send_set :: proc(req: ^Redis_Req) -> bool {
	req.phase = .Claim_Set
	set_late_cancel(req.hold, redis_req_cancel, req)
	ttl_buf: [24]u8
	ttl := strconv.write_int(ttl_buf[:], i64(req.claim_secs), 10)
	return rstore.command_send(req.client, &req.cmd, []string{"SET", req.key, string(req.claim_val), "NX", "EX", ttl}, redis_claim_done, req)
}

// redis_send_get sends the read of the value that blocked the claim.
@(private, require_results)
redis_send_get :: proc(req: ^Redis_Req) -> bool {
	req.phase = .Claim_Get
	set_late_cancel(req.hold, redis_req_cancel, req)
	return rstore.command_send(req.client, &req.cmd, []string{"GET", req.key}, redis_claim_done, req)
}

// redis_claim_fail applies the failure rule to a claim that got no usable reply. A claim that was
// sent may still have reached Redis; it is taken back, or repeats would wait for its end.
@(private)
redis_claim_fail :: proc(req: ^Redis_Req, sent: bool) {
	if sent {
		redis_delete_later(req)
	}
	if req.d.redis.on_failure == .Refuse {
		req.outcome = .Refused
	} else {
		req.outcome = .Bypass
		req.bypass = true
	}
	_ = req.late.run(req.hold, redis_claim_resume, req)
}

// redis_req_cancel cancels the pending Redis command of one request state, and takes back a claim
// that may have reached Redis although nobody waits for its handler any more.
@(private)
redis_req_cancel :: proc(data: rawptr) {
	req := cast(^Redis_Req)data
	if req != nil {
		rstore.command_cancel(&req.cmd)
		if req.phase == .Claim_Set {
			redis_delete_later(req)
		}
	}
}

// redis_claim_done finishes a claim or read command and resumes the request or reads on.
@(private)
redis_claim_done :: proc(cmd: ^rstore.Command, result: rstore.Result, reply: ^redis.Owned_Reply, user_data: rawptr) {
	_ = cmd
	req := cast(^Redis_Req)user_data
	set_late_cancel(req.hold, nil, nil)
	switch req.phase {
	case .Claim_Set:
		if result == .Ok {
			err := redis.reply_status_error(reply.reply)
			redis.reply_destroy(reply)
			if err == .None {
				req.claimed = true
				req.outcome = .New
				_ = req.late.run(req.hold, redis_claim_resume, req)
				return
			}
			if err == .Nil_Reply {
				if redis_send_get(req) {
					return
				}
				set_late_cancel(req.hold, nil, nil)
				redis_claim_fail(req, false)
				return
			}
			redis_claim_fail(req, false)
			return
		}
		redis.reply_destroy(reply)
		redis_claim_fail(req, result == .Timeout || result == .Closed)
	case .Claim_Get:
		if result != .Ok {
			redis.reply_destroy(reply)
			redis_claim_fail(req, false)
			return
		}
		val, err := redis.reply_string(reply.reply)
		if err == .Nil_Reply {
			redis.reply_destroy(reply)
			if req.attempts == 0 {
				req.attempts = 1
				if redis_send_set(req) {
					return
				}
				set_late_cancel(req.hold, nil, nil)
			}
			req.outcome = .In_Progress
			_ = req.late.run(req.hold, redis_claim_resume, req)
			return
		}
		if err != .None {
			redis.reply_destroy(reply)
			redis_claim_fail(req, false)
			return
		}
		parsed := redis_parse_existing(req, transmute([]u8)val)
		redis.reply_destroy(reply)
		if !parsed {
			redis_claim_fail(req, false)
			return
		}
		_ = req.late.run(req.hold, redis_claim_resume, req)
	case .Store, .Delete:
		redis.reply_destroy(reply)
	}
}

// redis_parse_existing reads one stored value and sets the outcome of the request.
@(private, require_results)
redis_parse_existing :: proc(req: ^Redis_Req, val: []u8) -> bool {
	if len(val) < 2 || val[0] != REDIS_VALUE_VERSION {
		return false
	}
	switch val[1] {
	case REDIS_KIND_CLAIM:
		if len(val) != REDIS_CLAIM_LEN {
			return false
		}
		fp, ok := endian.get_u64(val[2 + REDIS_OWNER_LEN:], .Big)
		if !ok {
			return false
		}
		if fp != req.fingerprint {
			req.outcome = .Conflict
		} else {
			req.outcome = .In_Progress
		}
		return true
	case REDIS_KIND_DONE:
		saved, fp, ok := redis_done_parse(req.arena, val)
		if !ok {
			return false
		}
		if fp != req.fingerprint {
			req.outcome = .Conflict
			return true
		}
		req.replay = saved
		req.outcome = .Replay
		return true
	}
	return false
}

// redis_done_parse validates one finished value and copies its answer into the arena. Every
// length is checked against what is left before it is used; Redis content is untrusted.
@(private, require_results)
redis_done_parse :: proc(arena: mem.Allocator, val: []u8) -> (saved: Saved_Response, fp: u64, ok: bool) {
	if len(val) < REDIS_DONE_HEAD || len(val) > REDIS_VALUE_MAX {
		return {}, 0, false
	}
	if val[0] != REDIS_VALUE_VERSION || val[1] != REDIS_KIND_DONE {
		return {}, 0, false
	}
	fp64, fp_ok := endian.get_u64(val[2:10], .Big)
	status, st_ok := endian.get_u16(val[10:12], .Big)
	count16, ct_ok := endian.get_u16(val[12:14], .Big)
	if !fp_ok || !st_ok || !ct_ok || status < 200 || status > 599 {
		return {}, 0, false
	}
	pos := REDIS_DONE_HEAD
	content_type, cok := redis_read_field(arena, val, &pos)
	if !cok {
		return {}, 0, false
	}
	location, lok := redis_read_field(arena, val, &pos)
	if !lok {
		return {}, 0, false
	}
	body, bok := redis_read_field(arena, val, &pos)
	if !bok {
		return {}, 0, false
	}
	count := int(count16)
	headers: []Static_Header
	if count > 0 {
		arr, aerr := make([]Static_Header, count, arena)
		if aerr != nil {
			return {}, 0, false
		}
		headers = arr
	}
	for i in 0 ..< count {
		line_len, lok2 := redis_read_u32(val, &pos)
		name_len, nok := redis_read_u32(val, &pos)
		if !lok2 || !nok {
			return {}, 0, false
		}
		if u64(name_len) + 4 > u64(line_len) {
			return {}, 0, false
		}
		if u64(line_len) > u64(len(val)) - u64(pos) {
			return {}, 0, false
		}
		line := val[pos:pos + int(line_len)]
		pos += int(line_len)
		nl := int(name_len)
		if line[len(line) - 2] != '\r' || line[len(line) - 1] != '\n' {
			return {}, 0, false
		}
		if line[nl] != ':' || line[nl + 1] != ' ' {
			return {}, 0, false
		}
		prepared, pok := static_header(string(line[:nl]), string(line[nl + 2:len(line) - 2]), arena)
		if !pok {
			return {}, 0, false
		}
		headers[i] = prepared
	}
	if pos != len(val) {
		return {}, 0, false
	}
	saved = Saved_Response{
		status       = status,
		content_type = content_type,
		location     = location,
		body         = body,
		headers      = headers,
	}
	return saved, fp64, true
}

// redis_read_u32 reads one big-endian length at pos and advances past it.
@(private, require_results)
redis_read_u32 :: proc(val: []u8, pos: ^int) -> (u32, bool) {
	if pos^ < 0 || u64(pos^) + 4 > u64(len(val)) {
		return 0, false
	}
	v, ok := endian.get_u32(val[pos^:pos^ + 4], .Big)
	if !ok {
		return 0, false
	}
	pos^ += 4
	return v, true
}

// redis_read_field copies one length-framed field of a finished value into the arena.
@(private, require_results)
redis_read_field :: proc(arena: mem.Allocator, val: []u8, pos: ^int) -> ([]u8, bool) {
	n, ok := redis_read_u32(val, pos)
	if !ok {
		return nil, false
	}
	if u64(n) > u64(len(val)) - u64(pos^) {
		return nil, false
	}
	if n == 0 {
		return nil, true
	}
	buf, err := make([]u8, int(n), arena)
	if err != nil {
		return nil, false
	}
	copy(buf, val[pos^:pos^ + int(n)])
	pos^ += int(n)
	return buf, true
}

// redis_claim_resume continues the chain after the claim, or answers the decided refusal.
@(private)
redis_claim_resume :: proc(r: ^Request, data: rawptr) -> Res {
	req := cast(^Redis_Req)data
	switch req.outcome {
	case .Refused:
		return Http_Error{status = 503, message = "Service Unavailable"}
	case .Bypass:
		return req.late.next(r)
	case .In_Progress:
		return Http_Error{status = 409, message = "idempotency key is in progress"}
	case .Conflict:
		return Http_Error{status = 422, message = "idempotency key conflict"}
	case .Replay:
		for h in req.replay.headers {
			_ = header_static(r, h)
		}
		_ = header_static(r, req.d.replayed)
		body := Body{status = req.replay.status}
		if len(req.replay.content_type) > 0 {
			body.content_type = string(req.replay.content_type)
		}
		if len(req.replay.location) > 0 {
			body.location = string(req.replay.location)
		}
		if len(req.replay.body) > 0 {
			body.data = req.replay.body
		}
		return body
	case .New:
		return redis_resume_new(r, req)
	case .Cleanup_Error, .None:
		return Http_Error{status = 500, message = "idempotency hook memory"}
	}
	return Http_Error{status = 500, message = "idempotency hook memory"}
}

// redis_resume_new installs the answer hooks of a claimed key and runs the handler.
@(private, require_results)
redis_resume_new :: proc(r: ^Request, req: ^Redis_Req) -> Res {
	baseline, bok := resp_headers_snapshot(r, r.arena)
	if !bok {
		return redis_cleanup_delete(r, req)
	}
	req.baseline = baseline
	if !hook_add_answer(r, redis_answer_hook, req, redis_move_baseline) {
		return redis_cleanup_delete(r, req)
	}
	if !on_finish(r, redis_finish_hook, req) {
		req.done = true
		return redis_cleanup_delete(r, req)
	}
	return req.late.next(r)
}

// redis_cleanup_delete removes a claim whose hooks could not be installed, then answers 500.
@(private, require_results)
redis_cleanup_delete :: proc(r: ^Request, req: ^Redis_Req) -> Res {
	req.outcome = .Cleanup_Error
	req.done = true
	hold, hok := req.late.reserve(r, 0)
	if !hok {
		return Http_Error{status = 500, message = "idempotency hook memory"}
	}
	req.hold = hold
	req.phase = .Delete
	set_late_cancel(hold, redis_req_cancel, req)
	if !redis_send_delete(req, redis_delete_done_late) {
		set_late_cancel(hold, nil, nil)
		return Http_Error{status = 500, message = "idempotency hook memory"}
	}
	return Later{}
}

// redis_send_delete sends the owner-checked claim deletion with the given callback.
@(private, require_results)
redis_send_delete :: proc(req: ^Redis_Req, done: proc(cmd: ^rstore.Command, result: rstore.Result, reply: ^redis.Owned_Reply, user_data: rawptr)) -> bool {
	return rstore.command_send(req.client, &req.cmd, []string{"EVAL", REDIS_DELETE_SCRIPT, "1", req.key, string(req.claim_val)}, done, req, 3, 1)
}

// redis_delete_done_late finishes a cleanup deletion and resumes with the 500 answer.
@(private)
redis_delete_done_late :: proc(cmd: ^rstore.Command, result: rstore.Result, reply: ^redis.Owned_Reply, user_data: rawptr) {
	_ = cmd
	_ = result
	req := cast(^Redis_Req)user_data
	set_late_cancel(req.hold, nil, nil)
	redis.reply_destroy(reply)
	_ = req.late.run(req.hold, redis_claim_resume, req)
}
