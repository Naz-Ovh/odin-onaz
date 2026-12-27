package upstream

import "core:testing"
import "onaz:net/http/parse"
import "onaz:net/loop"

// Rig is a loop, a fake target and a client that talks to it.
Rig :: struct {
	l: loop.Loop,
	f: Fake,
	c: Client,
}

// rig_start brings up the loop, the fake and the client. It reports a failure to the test.
rig_start :: proc(
	t: ^testing.T,
	r: ^Rig,
	options := Options{},
	extra_targets: []string = nil,
	allocator := context.allocator,
) -> bool {
	if !testing.expect_value(t, loop.loop_init(&r.l, 4096, 64, allocator), loop.Error.None) {
		return false
	}
	if !testing.expect(t, fake_start(&r.f, &r.l), "the fake target did not start") {
		loop.loop_destroy(&r.l)
		return false
	}
	buf: [64]u8
	targets: [8]string
	targets[0] = fake_target(&r.f, buf[:])
	n := 1
	for extra in extra_targets {
		targets[n] = extra
		n += 1
	}
	if !testing.expect_value(t, client_init(&r.c, &r.l, targets[:n], options, allocator), Error.None) {
		fake_stop(&r.f)
		loop.loop_destroy(&r.l)
		return false
	}
	return true
}

// rig_stop destroys the client first, then the fake and the loop.
rig_stop :: proc(r: ^Rig) {
	client_destroy(&r.c)
	fake_stop(&r.f)
	loop.loop_destroy(&r.l)
}

// Probe is an exchange that records what it sees.
Probe :: struct {
	x:                   Exchange,
	status:              int,
	heads, ends:         int,
	head_dones:          int,
	body_at_head_done:   int, // Body bytes seen when on_head_done ran.
	writables:           int,
	err:                 Error,
	head_text, body:     [dynamic]u8,
	counter:             ^int, // Counts the ended exchanges.
	on_head_hook:        proc(p: ^Probe),
	on_head_done_hook:   proc(p: ^Probe),
	on_body_hook:        proc(p: ^Probe),
	on_end_hook:         proc(p: ^Probe),
	on_writable_hook:    proc(p: ^Probe),
	user:                rawptr,
}

probe_free :: proc(p: ^Probe) {
	delete(p.head_text)
	delete(p.body)
}

// probe_get prepares a probe for a request without a body. The caller starts it.
probe_get :: proc(p: ^Probe, path: string, method := "GET") {
	p.x.method, p.x.path = method, path
	p.x.on_head, p.x.on_head_done, p.x.on_body, p.x.on_end, p.x.on_writable = probe_head, probe_head_done, probe_body, probe_end, probe_writable
	p.x.data = p
}

probe_reset :: proc(p: ^Probe) {
	clear(&p.head_text)
	clear(&p.body)
	p.status, p.heads, p.ends, p.head_dones, p.body_at_head_done, p.writables, p.err = 0, 0, 0, 0, 0, 0, .None
}

probe_head :: proc(x: ^Exchange, status: int, reason: string, headers: []parse.Header) {
	p := cast(^Probe)x.data
	p.heads += 1
	p.status = status
	for h in headers {
		append(&p.head_text, h.name)
		append(&p.head_text, ": ")
		append(&p.head_text, h.value)
		append(&p.head_text, "\n")
	}
	if p.on_head_hook != nil {
		p.on_head_hook(p)
	}
}

probe_head_done :: proc(x: ^Exchange) {
	p := cast(^Probe)x.data
	p.head_dones += 1
	p.body_at_head_done = len(p.body)
	if p.on_head_done_hook != nil {
		p.on_head_done_hook(p)
	}
}

probe_body :: proc(x: ^Exchange, data: []u8) {
	p := cast(^Probe)x.data
	append(&p.body, ..data)
	if p.on_body_hook != nil {
		p.on_body_hook(p)
	}
}

probe_end :: proc(x: ^Exchange, err: Error) {
	p := cast(^Probe)x.data
	p.ends += 1
	p.err = err
	if p.counter != nil {
		p.counter^ += 1
	}
	if p.on_end_hook != nil {
		p.on_end_hook(p)
	}
}

probe_writable :: proc(x: ^Exchange) {
	p := cast(^Probe)x.data
	p.writables += 1
	if p.on_writable_hook != nil {
		p.on_writable_hook(p)
	}
}

// run_one starts a GET and waits until it ended.
run_one :: proc(t: ^testing.T, r: ^Rig, p: ^Probe, path: string, method := "GET") -> bool {
	done := 0
	p.counter = &done
	defer p.counter = nil
	probe_get(p, path, method)
	if !testing.expect_value(t, start(&r.c, &p.x), Error.None) {
		return false
	}
	ok := pump_until(&r.l, &done, 1)
	return testing.expect(t, ok, "the exchange did not end in time")
}

// body_is checks that the body of the probe is `size` made-up bytes.
body_is :: proc(p: ^Probe, size: int) -> bool {
	if len(p.body) != size {
		return false
	}
	for i in 0 ..< size {
		if p.body[i] != pattern(i) {
			return false
		}
	}
	return true
}
