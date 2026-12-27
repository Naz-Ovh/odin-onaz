package upstream

import "core:testing"

// Case is one answer of the target and what the client must make of it.
@(private = "file")
Case :: struct {
	name:    string,
	reply:   string,
	method:  string,
	err:     Error,
	status:  int,
	body:    string,
	reuse:   bool, // The connection must be kept.
	closing: bool, // The target closes after the answer.
}

@(private = "file")
run_case :: proc(t: ^testing.T, c: Case) {
	r: Rig
	if !rig_start(t, &r, Options{max_head_bytes = 120}) {
		return
	}
	defer rig_stop(&r)
	r.f.reply, r.f.close_after = c.reply, c.closing
	p := new(Probe)
	defer free(p)
	defer probe_free(p)
	method := c.method if c.method != "" else "GET"
	if !run_one(t, &r, p, "/", method) {
		return
	}
	testing.expectf(t, p.err == c.err, "%s: error %v, wanted %v", c.name, p.err, c.err)
	testing.expectf(t, p.ends == 1, "%s: on_end ran %d times", c.name, p.ends)
	testing.expectf(t, string(p.body[:]) == c.body, "%s: body %q", c.name, string(p.body[:]))
	if c.err == .None {
		testing.expectf(t, p.status == c.status, "%s: status %d", c.name, p.status)
		testing.expectf(t, p.heads == 1, "%s: on_head ran %d times", c.name, p.heads)
	}
	pump_for(&r.l, 20)
	kept := client_stats(&r.c).idle == 1
	testing.expectf(t, kept == c.reuse, "%s: kept connection is %v", c.name, kept)
}

@(test)
test_answers :: proc(t: ^testing.T) {
	cases := []Case {
		{name = "plain", reply = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nhi", status = 200, body = "hi", reuse = true},
		{name = "mixed case name", reply = "HTTP/1.1 200 OK\r\ncontent-LENGTH: 2\r\n\r\nhi", status = 200, body = "hi", reuse = true},
		{name = "same length twice", reply = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nContent-Length: 2\r\n\r\nhi", status = 200, body = "hi", reuse = true},
		{name = "two lengths", reply = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nContent-Length: 3\r\n\r\nhi!", err = .Bad_Answer},
		{name = "length and chunks", reply = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nhi\r\n0\r\n\r\n", err = .Bad_Answer},
		{name = "broken chunk", reply = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\nhi\r\n0\r\n\r\n", err = .Bad_Answer, status = 200, body = ""},
		{name = "chunks", reply = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nhi\r\n3;x=y\r\nabc\r\n0\r\nT: 1\r\n\r\n", status = 200, body = "hiabc", reuse = true},
		{name = "100 first", reply = "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 103 Early Hints\r\nLink: x\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 1\r\n\r\nx", status = 200, body = "x", reuse = true},
		{name = "101", reply = "HTTP/1.1 101 Switching Protocols\r\n\r\n", err = .Bad_Answer},
		{name = "204", reply = "HTTP/1.1 204 No Content\r\n\r\n", status = 204, reuse = true},
		{name = "204 with length", reply = "HTTP/1.1 204 No Content\r\nContent-Length: 4\r\n\r\n", status = 204, reuse = true},
		{name = "304", reply = "HTTP/1.1 304 Not Modified\r\nContent-Length: 4\r\n\r\n", status = 304, reuse = true},
		{name = "head", method = "HEAD", reply = "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\n", status = 200, reuse = true},
		{name = "until close", reply = "HTTP/1.1 200 OK\r\n\r\nabc", status = 200, body = "abc", closing = true},
		{name = "http 1.0", reply = "HTTP/1.0 200 OK\r\nContent-Length: 2\r\n\r\nhi", status = 200, body = "hi"},
		{name = "http 1.0 keep alive", reply = "HTTP/1.0 200 OK\r\nConnection: Keep-Alive\r\nContent-Length: 2\r\n\r\nhi", status = 200, body = "hi", reuse = true},
		{name = "connection close", reply = "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 2\r\n\r\nhi", status = 200, body = "hi"},
		{name = "connection token list", reply = "HTTP/1.1 200 OK\r\nConnection: foo, Close\r\nContent-Length: 2\r\n\r\nhi", status = 200, body = "hi"},
		{name = "coding before chunked", reply = "HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip, chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n", err = .Bad_Answer},
		{name = "coding without chunked", reply = "HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip\r\n\r\nabc", err = .Bad_Answer, closing = true},
		{name = "identity coding", reply = "HTTP/1.1 200 OK\r\nTransfer-Encoding: identity\r\n\r\nabc", err = .Bad_Answer, closing = true},
		{name = "chunked twice in one line", reply = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked, chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n", err = .Bad_Answer},
		{name = "chunked on two lines", reply = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n", err = .Bad_Answer},
		{name = "chunked after a coding line", reply = "HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n", err = .Bad_Answer},
		{name = "empty coding", reply = "HTTP/1.1 200 OK\r\nTransfer-Encoding:\r\n\r\nabc", err = .Bad_Answer, closing = true},
		{name = "chunked in other case", reply = "HTTP/1.1 200 OK\r\ntransfer-encoding: ChunkeD\r\n\r\n3\r\nabc\r\n0\r\n\r\n", status = 200, body = "abc", reuse = true},
		{name = "garbage", reply = "NOT HTTP AT ALL\r\n\r\n", err = .Bad_Answer},
		{name = "bad status", reply = "HTTP/1.1 999 X\r\n\r\n", err = .Bad_Answer},
		{name = "head too long", reply = "HTTP/1.1 200 OK\r\nX: 0123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789\r\nContent-Length: 0\r\n\r\n", err = .Bad_Answer},
		{name = "length unparsable", reply = "HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\n", err = .Bad_Answer},
		{name = "empty body", reply = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n", status = 200, reuse = true},
		{name = "short body", reply = "HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nabc", err = .Closed, closing = true, body = "abc"},
	}
	for c in cases {
		run_case(t, c)
	}
}
