package idempotency

import "core:encoding/endian"
import "core:strconv"
import "core:sync"
import redis "onaz:db/redis"
import rstore "onaz:ono/middleware/redis_store"

// redis_answer_fail applies the failure rule to an answer that could not be stored. The claim
// stays until its time ends, so a repeat cannot run the handler a second time.
@(private)
redis_answer_fail :: proc(res: ^Res, req: ^Redis_Req) {
	if req.d.redis.on_failure == .Refuse {
		res^ = Http_Error{status = 503, message = "Service Unavailable"}
	}
}

// redis_answer_hook stores a kept answer before it goes out, or removes the claim of an answer
// that must not be kept. The block guard is not held on entry; it is held while the plan is made.
@(private)
redis_answer_hook :: proc(r: ^Request, res: ^Res, data: rawptr) {
	req := cast(^Redis_Req)data
	if req == nil || req.done || req.bypass {
		return
	}
	req.done = true
	block, locked := block_lock(r)
	defer if locked {
		sync.mutex_unlock(&block.mu)
	}
	body, is_body := res^.(Body)
	if !is_body {
		redis_answer_delete(r, res, req)
		return
	}
	status := body.status
	if status == 0 {
		status = 200
	}
	if !status_kept(status) || len(body.data) > req.d.max_bytes {
		redis_answer_delete(r, res, req)
		return
	}
	skip := [2]string{"Idempotency-Replayed", "Age"}
	saved, ok := saved_response_build(r, res, r.arena, skip[:], req.baseline)
	if !ok {
		redis_answer_delete(r, res, req)
		return
	}
	done_val, vok := redis_done_encode(r, req, saved)
	if !vok {
		redis_answer_delete(r, res, req)
		return
	}
	req.done_val = done_val
	if req.client == nil {
		redis_answer_fail(res, req)
		return
	}
	hold, hok := answer_hold(r)
	if !hok {
		redis_answer_fail(res, req)
		return
	}
	req.hold = hold
	req.phase = .Store
	set_late_cancel(hold, redis_req_cancel, req)
	ttl_buf: [24]u8
	ttl := strconv.write_int(ttl_buf[:], i64(req.d.lifetime_seconds), 10)
	args := []string{"EVAL", REDIS_STORE_SCRIPT, "1", req.key, string(req.claim_val), string(done_val), ttl}
	if !rstore.command_send(req.client, &req.cmd, args, redis_store_done, req, 3, 1) {
		set_late_cancel(hold, nil, nil)
		redis_answer_fail(res, req)
	}
}

// redis_answer_delete removes the claim of an answer that must not be kept, before it goes out.
@(private)
redis_answer_delete :: proc(r: ^Request, res: ^Res, req: ^Redis_Req) {
	_ = r
	if req.client == nil {
		redis_answer_fail(res, req)
		return
	}
	hold, hok := answer_hold(r)
	if !hok {
		redis_answer_fail(res, req)
		return
	}
	req.hold = hold
	req.phase = .Delete
	set_late_cancel(hold, redis_req_cancel, req)
	if !redis_send_delete(req, redis_delete_done_answer) {
		set_late_cancel(hold, nil, nil)
		redis_answer_fail(res, req)
	}
}

// redis_done_encode writes one finished value in the request arena. It refuses answers whose
// encoded form does not fit the configured limit, as the memory store refuses oversize answers.
@(private, require_results)
redis_done_encode :: proc(r: ^Request, req: ^Redis_Req, saved: Saved_Response) -> ([]u8, bool) {
	header_count: u64 = 0
	for h in saved.headers {
		if len(h.line) > 0 {
			header_count += 1
		}
	}
	if header_count > u64(max(u16)) {
		return nil, false
	}
	total: u64 = REDIS_DONE_HEAD
	total += 4 + u64(len(saved.content_type))
	total += 4 + u64(len(saved.location))
	total += 4 + u64(len(saved.body))
	for h in saved.headers {
		if len(h.line) > 0 {
			total += 8 + u64(len(h.line))
		}
	}
	if total > u64(req.d.max_bytes) || total > u64(max(int)) {
		return nil, false
	}
	buf, err := make([]u8, int(total), r.arena)
	if err != nil {
		return nil, false
	}
	buf[0] = REDIS_VALUE_VERSION
	buf[1] = REDIS_KIND_DONE
	pos := 2
	if !endian.put_u64(buf[pos:pos + 8], .Big, req.fingerprint) {
		return nil, false
	}
	pos += 8
	if !endian.put_u16(buf[pos:pos + 2], .Big, saved.status) {
		return nil, false
	}
	pos += 2
	if !endian.put_u16(buf[pos:pos + 2], .Big, u16(header_count)) {
		return nil, false
	}
	pos += 2
	pos = redis_write_field(buf, pos, saved.content_type)
	pos = redis_write_field(buf, pos, saved.location)
	pos = redis_write_field(buf, pos, saved.body)
	for h in saved.headers {
		if len(h.line) == 0 {
			continue
		}
		if !endian.put_u32(buf[pos:pos + 4], .Big, u32(len(h.line))) || !endian.put_u32(buf[pos + 4:pos + 8], .Big, u32(h.name_len)) {
			return nil, false
		}
		pos += 8
		pos += copy(buf[pos:], transmute([]u8)h.line)
	}
	if pos != len(buf) {
		return nil, false
	}
	return buf, true
}

// redis_write_field writes one length-framed field; the caller sized the buffer for it.
@(private, require_results)
redis_write_field :: proc(buf: []u8, pos: int, field: []u8) -> int {
	_ = endian.put_u32(buf[pos:pos + 4], .Big, u32(len(field)))
	n := pos + 4
	n += copy(buf[n:], field)
	return n
}

// redis_store_done finishes a store command: release on success, else the failure rule decides.
@(private)
redis_store_done :: proc(cmd: ^rstore.Command, result: rstore.Result, reply: ^redis.Owned_Reply, user_data: rawptr) {
	_ = cmd
	req := cast(^Redis_Req)user_data
	set_late_cancel(req.hold, nil, nil)
	stored := false
	if result == .Ok {
		v, err := redis.reply_integer(reply.reply)
		stored = err == .None && v == 1
	}
	redis.reply_destroy(reply)
	if stored || req.d.redis.on_failure == .Go_On {
		_ = answer_release(req.hold)
	} else {
		_ = answer_replace(req.hold, Http_Error{status = 503, message = "Service Unavailable"})
	}
}

// redis_delete_done_answer finishes a claim deletion of a held answer.
@(private)
redis_delete_done_answer :: proc(cmd: ^rstore.Command, result: rstore.Result, reply: ^redis.Owned_Reply, user_data: rawptr) {
	_ = cmd
	req := cast(^Redis_Req)user_data
	set_late_cancel(req.hold, nil, nil)
	removed := false
	if result == .Ok {
		v, err := redis.reply_integer(reply.reply)
		removed = err == .None && v >= 0
	}
	redis.reply_destroy(reply)
	if removed || req.d.redis.on_failure == .Go_On {
		_ = answer_release(req.hold)
	} else {
		_ = answer_replace(req.hold, Http_Error{status = 503, message = "Service Unavailable"})
	}
}

// redis_finish_hook removes the claim when the answer hook never ran, such as for a stream or
// a request the client left. The answer already went out, so the deletion runs in the background.
@(private)
redis_finish_hook :: proc(r: ^Request, status: u16, body_bytes: int, data: rawptr) {
	_ = r
	_ = status
	_ = body_bytes
	req := cast(^Redis_Req)data
	if req == nil || req.done || req.bypass {
		return
	}
	req.done = true
	redis_delete_later(req)
}

// redis_delete_later removes a claim without anyone waiting for it. The command copies the key and
// the claim, so the request arena may go.
@(private)
redis_delete_later :: proc(req: ^Redis_Req) {
	lp := req.loop_state
	if lp == nil || lp.client == nil {
		return
	}
	del, err := new(Redis_Delete, lp.allocator)
	if err != nil {
		return // The claim then ends with its own time.
	}
	del.allocator = lp.allocator
	args := []string{"EVAL", REDIS_DELETE_SCRIPT, "1", req.key, string(req.claim_val)}
	if !rstore.command_send(lp.client, &del.cmd, args, redis_delete_later_done, del, 3, 1) {
		free(del, del.allocator)
	}
}

// redis_delete_later_done ends one background deletion. It reads nothing of the finished request.
@(private)
redis_delete_later_done :: proc(cmd: ^rstore.Command, result: rstore.Result, reply: ^redis.Owned_Reply, user_data: rawptr) {
	_ = cmd
	_ = result
	redis.reply_destroy(reply)
	del := cast(^Redis_Delete)user_data
	free(del, del.allocator)
}

// redis_move_baseline moves head texts in the texts that the Redis hooks keep.
@(private)
redis_move_baseline :: proc(node: ^Hook_Node, old_lo, old_hi: uintptr, new_base: uintptr) {
	req := cast(^Redis_Req)node.data
	if req == nil {
		return
	}
	rel := Reloc{active = new_base != old_lo, lo = old_lo, hi = old_hi, new_base = new_base}
	for &h in req.baseline {
		relocate_string(&h.name, rel)
		relocate_string(&h.value, rel)
	}
	relocate_string(&req.key, rel)
	redis_relocate_bytes(&req.claim_val, rel)
	redis_relocate_bytes(&req.done_val, rel)
}

// redis_relocate_bytes moves a byte slice that starts inside the old head range.
@(private)
redis_relocate_bytes :: proc(s: ^[]u8, rel: Reloc) {
	if !rel.active || len(s^) == 0 {
		return
	}
	p := uintptr(raw_data(s^))
	n := uintptr(len(s^))
	if p < rel.lo || p >= rel.hi || n > rel.hi - p {
		return
	}
	q := rel.new_base + (p - rel.lo)
	s^ = ([^]u8)(q)[:len(s^)]
}
