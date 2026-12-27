package upstream

import "core:testing"

// Upload sends a byte string as the request body, in pieces, and waits for on_writable
// whenever send_body says so.
Upload :: struct {
	data:     []u8,
	pos:      int,
	piece:    int,
	failures: int,
	waits:    int,
}

upload_step :: proc(p: ^Probe) {
	u := cast(^Upload)p.user
	for u.pos < len(u.data) {
		n := min(u.piece, len(u.data) - u.pos)
		last := u.pos + n == len(u.data)
		sent_all, err := send_body(&p.x, u.data[u.pos:u.pos + n], last)
		if err != .None {
			u.failures += 1
			return
		}
		u.pos += n
		if !sent_all {
			u.waits += 1
			return
		}
	}
}

upload_writable :: proc(p: ^Probe) {
	upload_step(p)
}

// start_upload begins a POST whose body is sent from `u`.
start_upload :: proc(t: ^testing.T, r: ^Rig, p: ^Probe, u: ^Upload, chunked: bool, path := "/up") -> bool {
	probe_get(p, path, "POST")
	p.x.has_body = true
	p.x.body_bytes = nil if chunked else u64(len(u.data))
	p.user = u
	p.on_writable_hook = upload_writable
	if !testing.expect_value(t, start(&r.c, &p.x), Error.None) {
		return false
	}
	upload_step(p)
	return true
}

@(test)
test_body_with_length_in_pieces :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	data: [1000]u8
	for i in 0 ..< len(data) {
		data[i] = pattern(i)
	}
	// The first round has to connect, so the first piece waits. The second uses the kept connection.
	for round in 0 ..< 2 {
		p := new(Probe)
		defer free(p)
		defer probe_free(p)
		u := Upload {
			data  = data[:],
			piece = 300,
		}
		done := 0
		p.counter = &done
		defer p.counter = nil
		if !start_upload(t, &r, p, &u, false) {
			return
		}
		testing.expect(t, pump_until(&r.l, &done, 1), "no end")
		testing.expect_value(t, p.err, Error.None)
		testing.expect_value(t, len(p.body), len(data))
		testing.expect_value(t, u.failures, 0)
		if round == 0 {
			testing.expect(t, u.waits > 0, "the first piece had to wait for the connection")
		}
		testing.expect_value(t, r.f.accepted, 1)
	}
	req := r.f.requests[1]
	testing.expect_value(t, len(req.body), len(data))
	testing.expect(t, contains_text(req.head, "Content-Length: 1000\r\n"), "no length in the head")
	testing.expect(t, !contains_text(req.head, "Transfer-Encoding"), "chunks and length together")
}

contains_text :: proc(text, part: string) -> bool {
	for i in 0 ..= len(text) - len(part) {
		if text[i:i + len(part)] == part {
			return true
		}
	}
	return false
}

@(test)
test_body_in_chunks_is_exact_with_backpressure :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	size := 6 << 20
	data := make([]u8, size)
	defer delete(data)
	for i in 0 ..< size {
		data[i] = pattern(i)
	}
	p := new(Probe)
	defer free(p)
	defer probe_free(p)
	u := Upload {
		data  = data,
		piece = 700 * 1024,
	}
	done := 0
	p.counter = &done
	defer p.counter = nil
	if !start_upload(t, &r, p, &u, true) {
		return
	}
	testing.expect(t, pump_until(&r.l, &done, 1, 20000), "no end")
	testing.expect_value(t, p.err, Error.None)
	testing.expect_value(t, u.failures, 0)
	testing.expect_value(t, len(p.body), size)
	testing.expect(t, contains_text(r.f.requests[0].head, "Transfer-Encoding: chunked\r\n"), "no chunks")
	same := len(r.f.requests[0].body) == size
	for i in 0 ..< min(size, len(r.f.requests[0].body)) {
		if r.f.requests[0].body[i] != pattern(i) {
			same = false
			break
		}
	}
	testing.expect(t, same, "the target saw other bytes")
	testing.expect(t, u.waits > 0, "a slow target should make send_body wait")
}

// A chunked body of small pieces, with an empty last piece.
@(test)
test_small_chunks_and_empty_last :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	p := new(Probe)
	defer free(p)
	defer probe_free(p)
	done := 0
	p.counter = &done
	defer p.counter = nil
	probe_get(p, "/c", "PUT")
	p.x.has_body = true
	testing.expect_value(t, start(&r.c, &p.x), Error.None)
	for piece in ([]string{"a", "", "bcd", "efghijklmnopqrstu"}) {
		_, err := send_body(&p.x, transmute([]u8)piece, false)
		testing.expect_value(t, err, Error.None)
	}
	_, err := send_body(&p.x, nil, true)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, pump_until(&r.l, &done, 1), "no end")
	testing.expect_value(t, p.err, Error.None)
	testing.expect_value(t, string(p.body[:]), "abcdefghijklmnopqrstu")
}

@(test)
test_wrong_body_use :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	// A body piece without a body.
	p := new(Probe)
	defer free(p)
	defer probe_free(p)
	done := 0
	p.counter = &done
	defer p.counter = nil
	probe_get(p, "/")
	testing.expect_value(t, start(&r.c, &p.x), Error.None)
	_, err := send_body(&p.x, transmute([]u8)string("x"), true)
	testing.expect_value(t, err, Error.Invalid)
	testing.expect(t, pump_until(&r.l, &done, 1), "no end")
	// Too many bytes for the length ends the exchange.
	q := new(Probe)
	defer free(q)
	defer probe_free(q)
	q.counter = &done
	defer q.counter = nil
	probe_get(q, "/", "POST")
	q.x.has_body, q.x.body_bytes = true, u64(2)
	testing.expect_value(t, start(&r.c, &q.x), Error.None)
	_, err = send_body(&q.x, transmute([]u8)string("xyz"), true)
	testing.expect_value(t, err, Error.Invalid)
	testing.expect(t, pump_until(&r.l, &done, 2), "no end")
	testing.expect_value(t, q.err, Error.Invalid)
	// After the end: aborted.
	_, err = send_body(&q.x, nil, true)
	testing.expect_value(t, err, Error.Aborted)
	// A request that was never started.
	z: Exchange
	_, err = send_body(&z, nil, true)
	testing.expect_value(t, err, Error.Aborted)
}

// The target answers before the whole request is sent: pass it on, stop sending, close.
@(test)
test_early_answer :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	r.f.early = true
	r.f.reply = "HTTP/1.1 413 Too Large\r\nContent-Length: 2\r\n\r\nno"
	p := new(Probe)
	defer free(p)
	defer probe_free(p)
	done := 0
	p.counter = &done
	defer p.counter = nil
	probe_get(p, "/up", "POST")
	p.x.has_body, p.x.body_bytes = true, u64(5000)
	p.on_head_hook = proc(p: ^Probe) {
		_, err := send_body(&p.x, transmute([]u8)string("late"), false)
		assert(err == .Aborted)
	}
	testing.expect_value(t, start(&r.c, &p.x), Error.None)
	testing.expect(t, pump_until(&r.l, &done, 1), "no end")
	testing.expect_value(t, p.err, Error.None)
	testing.expect_value(t, p.status, 413)
	testing.expect_value(t, string(p.body[:]), "no")
	pump_for(&r.l, 20)
	testing.expect_value(t, client_stats(&r.c).idle, 0)
	_, err := send_body(&p.x, nil, true)
	testing.expect_value(t, err, Error.Aborted)
}

// A kept connection that the target closed meanwhile is replaced once, if that is safe.
@(test)
test_stale_kept_connection :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	r.f.reply = OK_REPLY
	p := new(Probe)
	defer free(p)
	defer probe_free(p)
	if !run_one(t, &r, p, "/warm") {
		return
	}
	// GET: the target drops the request on the kept connection. The client tries again.
	r.f.drop = 1
	probe_reset(p)
	if !run_one(t, &r, p, "/again") {
		return
	}
	testing.expect_value(t, p.err, Error.None)
	testing.expect_value(t, string(p.body[:]), "hello")
	testing.expect_value(t, r.f.accepted, 2)
	// POST: not safe to repeat, because the head went out.
	r.f.drop = 1
	probe_reset(p)
	if !run_one(t, &r, p, "/post", "POST") {
		return
	}
	testing.expect_value(t, p.err, Error.Closed)
	testing.expect_value(t, r.f.accepted, 2)
	// A fresh connection is not tried again, also for GET.
	pump_for(&r.l, 20)
	r.f.drop = 1
	probe_reset(p)
	if !run_one(t, &r, p, "/fresh") {
		return
	}
	testing.expect_value(t, p.err, Error.Closed)
	testing.expect_value(t, r.f.accepted, 3)
	// The answer that came partly is never tried again.
	r.f.drop = 0
	r.f.reply = "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhe"
	r.f.close_after = true
	probe_reset(p)
	if !run_one(t, &r, p, "/part") {
		return
	}
	testing.expect_value(t, p.err, Error.Closed)
	testing.expect_value(t, r.f.accepted, 4)
}
