#+build linux
package upstream

import "core:log"
import "core:os"
import "core:strconv"
import "core:testing"
import "onaz:net/loop"

// peak_kib reads the highest resident memory of the process, in KiB.
peak_kib :: proc() -> int {
	data, err := os.read_entire_file("/proc/self/status", context.allocator)
	if err != nil {
		return 0
	}
	defer delete(data)
	text := string(data)
	for i in 0 ..< len(text) - 6 {
		if text[i:i + 6] == "VmHWM:" {
			j := i + 6
			for text[j] == ' ' || text[j] == '\t' {
				j += 1
			}
			k := j
			for text[k] >= '0' && text[k] <= '9' {
				k += 1
			}
			value, _ := strconv.parse_int(text[j:k])
			return value
		}
	}
	return 0
}

// A Unix target closes after a big answer while the receiver has paused: no byte is lost.
@(test)
test_unix_target_closes_while_answer_is_paused :: proc(t: ^testing.T) {
	path := "build/.tmp/upstream_pause.sock"
	_ = os.remove(path)
	defer os.remove(path)
	l: loop.Loop
	if !testing.expect_value(t, loop.loop_init(&l), loop.Error.None) {
		return
	}
	defer loop.loop_destroy(&l)
	f: Fake
	if !fake_start(&f, &l, path) {
		log.warn("cannot listen on a Unix socket here; test skipped")
		return
	}
	defer fake_stop(&f)
	f.big, f.close_after = 50000, true
	c: Client
	if !testing.expect_value(t, client_init(&c, &l, {"unix:build/.tmp/upstream_pause.sock"}), Error.None) {
		return
	}
	defer client_destroy(&c)
	p := new(Probe)
	defer free(p)
	defer probe_free(p)
	done := 0
	p.counter = &done
	defer p.counter = nil
	probe_get(p, "/u")
	testing.expect_value(t, start(&c, &p.x), Error.None)
	pause(&p.x)
	pump_for(&l, 150)
	testing.expect_value(t, p.ends, 0)
	resume(&p.x)
	testing.expect(t, pump_until(&l, &done, 1), "no end")
	testing.expect_value(t, p.err, Error.None)
	testing.expect(t, body_is(p, 50000), "the body is not whole")
}

// A target on a Unix socket.
@(test)
test_unix_socket_target :: proc(t: ^testing.T) {
	path := "build/.tmp/upstream_test.sock"
	_ = os.remove(path)
	defer os.remove(path)
	l: loop.Loop
	if !testing.expect_value(t, loop.loop_init(&l), loop.Error.None) {
		return
	}
	defer loop.loop_destroy(&l)
	f: Fake
	if !fake_start(&f, &l, path) {
		log.warn("cannot listen on a Unix socket here; test skipped")
		return
	}
	defer fake_stop(&f)
	f.reply = OK_REPLY
	c: Client
	if !testing.expect_value(t, client_init(&c, &l, {"unix:build/.tmp/upstream_test.sock"}), Error.None) {
		return
	}
	defer client_destroy(&c)
	for _ in 0 ..< 2 {
		p := new(Probe)
		defer free(p)
		defer probe_free(p)
		done := 0
		p.counter = &done
		defer p.counter = nil
		probe_get(p, "/u")
		testing.expect_value(t, start(&c, &p.x), Error.None)
		testing.expect(t, pump_until(&l, &done, 1), "no end")
		testing.expect_value(t, p.err, Error.None)
		testing.expect_value(t, string(p.body[:]), "hello")
	}
	testing.expect_value(t, f.accepted, 1)
	testing.expect(t, contains_text(f.requests[0].head, "Host: localhost\r\n"), "no default Host")
	// A missing socket file cannot connect.
	c2: Client
	testing.expect_value(t, client_init(&c2, &l, {"unix:build/.tmp/no_such.sock"}), Error.None)
	defer client_destroy(&c2)
	q := new(Probe)
	defer free(q)
	defer probe_free(q)
	probe_get(q, "/u")
	err := start(&c2, &q.x)
	if err == .None {
		done := 0
		q.counter = &done
		defer q.counter = nil
		testing.expect(t, pump_until(&l, &done, 1), "no end")
		err = q.err
	}
	testing.expect_value(t, err, Error.Connect_Failed)
}
