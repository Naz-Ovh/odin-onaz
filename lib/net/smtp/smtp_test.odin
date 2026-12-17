package smtp
import "core:encoding/base64"
import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:net/loop"
@(private)
expect_contains :: proc(t: ^testing.T, got, want: string) {
	testing.expectf(t, strings.contains(got, want), "expected %q in %q", want, got)
}
@(test)
test_command_and_reply_parsers :: proc(t: ^testing.T) {
	buf := transmute([]u8)string("MAIL FROM:<a@b> SIZE=10\r\n")
	cmd: Command_Line
	testing.expect_value(t, parse_command(buf, &cmd), Command_Status.Complete)
	testing.expect_value(t, cmd.verb, "MAIL")
	testing.expect_value(t, cmd.arg, "FROM:<a@b> SIZE=10")
	testing.expect_value(t, cmd.consumed, len(buf))
	testing.expect(t, cmd.has_arg)
	noop := transmute([]u8)string("NOOP\r\n")
	testing.expect_value(t, parse_command(noop, &cmd), Command_Status.Complete)
	testing.expect_value(t, cmd.verb, "NOOP")
	testing.expect(t, !cmd.has_arg)
	testing.expect_value(t, parse_command(transmute([]u8)string("NOOP\r"), &cmd), Command_Status.Incomplete)
	testing.expect_value(t, parse_command(transmute([]u8)string("NOOP"), &cmd), Command_Status.Incomplete)
	testing.expect_value(t, parse_command(transmute([]u8)string("NOOP\n"), &cmd), Command_Status.Invalid)
	testing.expect_value(t, parse_command(transmute([]u8)string("\r\n"), &cmd), Command_Status.Invalid)
	testing.expect_value(t, parse_command(transmute([]u8)string("N00P\r\n"), &cmd), Command_Status.Invalid)
	line: Reply_Line
	testing.expect_value(t, parse_reply_line(transmute([]u8)string("250 OK\r\n"), &line), Command_Status.Complete)
	testing.expect_value(t, line.code, u16(250))
	testing.expect_value(t, line.text, "OK")
	testing.expect(t, !line.multiline)
	testing.expect_value(t, parse_reply_line(transmute([]u8)string("250-more\r\n"), &line), Command_Status.Complete)
	testing.expect(t, line.multiline)
	testing.expect_value(t, line.text, "more")
	testing.expect_value(t, parse_reply_line(transmute([]u8)string("25x OK\r\n"), &line), Command_Status.Invalid)
	multi := transmute([]u8)string("250-first\r\n250-second\r\n250 last\r\n")
	r: Reply
	testing.expect_value(t, parse_reply(multi, &r), Command_Status.Complete)
	testing.expect_value(t, r.code, u16(250))
	testing.expect_value(t, r.lines, 3)
	testing.expect_value(t, r.text, "last")
	testing.expect(t, r.multiline)
	testing.expect_value(t, r.consumed, len(multi))
	testing.expect_value(t, parse_reply(multi[:len(multi) - 2], &r), Command_Status.Incomplete)
	bad := transmute([]u8)string("250-first\r\n251 last\r\n")
	testing.expect_value(t, parse_reply(bad, &r), Command_Status.Invalid)
}
@(test)
test_dot_stuff_unstuff_chunked :: proc(t: ^testing.T) {
	content := ".alpha\r\n..beta\r\nnormal\r\n.\r\n..\r\nlast\r\n"
	stuffed := make([dynamic]u8, 0, 64, context.allocator)
	defer delete(stuffed)
	testing.expect_value(t, dot_stuff(transmute([]u8)string(content), &stuffed), Error.None)
	expect_contains(t, transmute(string)stuffed[:], "..alpha\r\n...beta\r\nnormal\r\n..\r\n...\r\nlast\r\n")
	whole := make([dynamic]u8, 0, 64, context.allocator)
	defer delete(whole)
	testing.expect_value(t, dot_unstuff(stuffed[:], &whole), Error.None)
	testing.expect_value(t, transmute(string)whole[:], content)
	wire := make([dynamic]u8, 0, 64, context.allocator)
	defer delete(wire)
	_ = append(&wire, ..stuffed[:])
	_ = append(&wire, ..transmute([]u8)string(".\r\n"))
	out := make([dynamic]u8, 0, 64, context.allocator)
	defer delete(out)
	u: Dot_Unstuffer
	done := false
	for i in 0 ..< len(wire) {
		consumed, d, err := dot_unstuff_feed(&u, wire[i:i + 1], &out)
		testing.expect_value(t, err, Error.None)
		if d {
			done = true
			testing.expect_value(t, consumed, 1)
		}
	}
	testing.expect(t, done)
	testing.expect_value(t, transmute(string)out[:], content)
	empty := make([dynamic]u8, 0, 8, context.allocator)
	defer delete(empty)
	u = {}
	used, finished, err := dot_unstuff_feed(&u, transmute([]u8)string(".\r\nQUIT"), &empty)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, finished)
	testing.expect_value(t, used, 3)
	testing.expect_value(t, len(empty), 0)
	lead := make([dynamic]u8, 0, 16, context.allocator)
	defer delete(lead)
	u = {}
	lead_wire := transmute([]u8)string("..hello\r\n.\r\n")
	for i in 0 ..< len(lead_wire) {
		_, d2, e2 := dot_unstuff_feed(&u, lead_wire[i:i + 1], &lead)
		testing.expect_value(t, e2, Error.None)
		if d2 { testing.expect(t, i == len(lead_wire) - 1) }
	}
	testing.expect_value(t, transmute(string)lead[:], ".hello\r\n")
}
@(test)
test_build_mime_variants :: proc(t: ^testing.T) {
	plain := Message{
		from      = "sender@example.com",
		to        = []string{"to@example.com"},
		cc        = []string{"cc@example.com"},
		bcc       = []string{"bcc@example.com"},
		subject   = "Hi there",
		text_body = "Hello\nWorld\r\n",
		headers   = []Header{{name = "X-Test", value = "yes"}},
	}
	out := make([dynamic]u8, 0, 512, context.allocator)
	defer delete(out)
	testing.expect_value(t, build_mime(plain, &out), Error.None)
	m := transmute(string)out[:]
	expect_contains(t, m, "From: <sender@example.com>\r\n")
	expect_contains(t, m, "To: <to@example.com>\r\n")
	expect_contains(t, m, "Cc: <cc@example.com>\r\n")
	expect_contains(t, m, "Subject: Hi there\r\n")
	expect_contains(t, m, "Date: ")
	expect_contains(t, m, "Message-ID: <")
	expect_contains(t, m, "MIME-Version: 1.0\r\n")
	expect_contains(t, m, "X-Test: yes\r\n")
	expect_contains(t, m, "Content-Type: text/plain; charset=utf-8\r\n")
	expect_contains(t, m, "Content-Transfer-Encoding: 8bit\r\n\r\nHello\r\nWorld\r\n")
	testing.expect(t, !strings.contains(m, "Bcc:"))
	html := Message{from = "a@b", to = []string{"c@d"}, subject = "HTML", html_body = "<b>Hi</b>"}
	clear(&out)
	testing.expect_value(t, build_mime(html, &out), Error.None)
	expect_contains(t, transmute(string)out[:], "Content-Type: text/html; charset=utf-8\r\n")
	expect_contains(t, transmute(string)out[:], "<b>Hi</b>\r\n")
	alt := Message{
		from      = "a@b",
		to        = []string{"c@d"},
		subject   = "Both",
		text_body = "plain",
		html_body = "<p>html</p>",
	}
	clear(&out)
	testing.expect_value(t, build_mime(alt, &out, "ALT"), Error.None)
	a := transmute(string)out[:]
	expect_contains(t, a, "Content-Type: multipart/alternative; boundary=\"ALT\"\r\n")
	expect_contains(t, a, "--ALT\r\nContent-Type: text/plain; charset=utf-8\r\n")
	expect_contains(t, a, "--ALT\r\nContent-Type: text/html; charset=utf-8\r\n")
	expect_contains(t, a, "--ALT--\r\n")
	utf := Message{from = "a@b", to = []string{"c@d"}, subject = "Hello 世界", text_body = "ok"}
	clear(&out)
	testing.expect_value(t, build_mime(utf, &out), Error.None)
	expect_contains(t, transmute(string)out[:], "Subject: =?UTF-8?B?SGVsbG8g5LiW55WM?=\r\n")
}
@(test)
test_build_mime_attachment_wrapping_and_injection :: proc(t: ^testing.T) {
	payload: [120]u8
	for i in 0 ..< len(payload) { payload[i] = u8(i) }
	msg := Message{
		from      = "a@b",
		to        = []string{"c@d"},
		subject   = "Files",
		text_body = "body",
		attachments = []Attachment{
			{filename = "data.bin", content_type = "application/octet-stream", data = payload[:]},
			{filename = "pic.png", content_type = "image/png", data = payload[:8], inline_cid = "cid-1"},
		},
	}
	out := make([dynamic]u8, 0, 1024, context.allocator)
	defer delete(out)
	testing.expect_value(t, build_mime(msg, &out, "ATT"), Error.None)
	m := transmute(string)out[:]
	expect_contains(t, m, "Content-Type: multipart/mixed; boundary=\"ATT\"\r\n")
	expect_contains(t, m, "Content-Disposition: attachment; filename=\"data.bin\"\r\n")
	expect_contains(t, m, "Content-Disposition: inline; filename=\"pic.png\"\r\n")
	expect_contains(t, m, "Content-ID: <cid-1>\r\n")
	expected := make([dynamic]u8, 0, 200, context.allocator)
	defer delete(expected)
	rest := payload[:]
	for len(rest) > 0 {
		take := min(len(rest), 57)
		encoded, berr := base64.encode(rest[:take], base64.ENC_TABLE)
		testing.expect(t, berr == nil)
		_ = append(&expected, ..transmute([]u8)encoded)
		_ = append(&expected, ..transmute([]u8)string("\r\n"))
		delete(encoded)
		rest = rest[take:]
	}
	expect_contains(t, m, transmute(string)expected[:])
	for v in ([3]string{"x\r\nBcc: evil@example.com", "x\n", "x\r"}) {
		before := len(out)
		bad := msg
		bad.subject = v
		testing.expect_value(t, build_mime(bad, &out, "B"), Error.Header_Injection)
		testing.expect_value(t, len(out), before)
	}
	cases := []Message{
		{from = "a@b\r\nX: y", to = []string{"c@d"}},
		{from = "a@b", to = []string{"c@d\r\nRCPT"}},
		{from = "a@b", to = []string{"c@d"}, bcc = []string{"e@f\n"}},
		{from = "a@b", to = []string{"c@d"}, reply_to = "x@y\r\n"},
		{from = "a@b", to = []string{"c@d"}, headers = []Header{{name = "X-Bad\r\n", value = "v"}}},
		{from = "a@b", to = []string{"c@d"}, headers = []Header{{name = "X", value = "v\r\n"}}},
		{from = "a@b", to = []string{"c@d"}, attachments = []Attachment{{filename = "a\r\n"}}},
		{from = "a@b", to = []string{"c@d"}, attachments = []Attachment{{filename = "a", content_type = "x\r\n"}}},
	}
	for bad in cases {
		clear(&out)
		testing.expect_value(t, build_mime(bad, &out), Error.Header_Injection)
		testing.expect_value(t, len(out), 0)
	}
	clear(&out)
	testing.expect_value(t, build_mime(msg, &out, "bad\r\n"), Error.Header_Injection)
	testing.expect_value(t, build_mime(Message{from = "a@b"}, &out), Error.Invalid_Argument)
}
@(private)
Capture :: struct {
	auth_calls:    int,
	auth_user:     [128]u8,
	auth_user_len: int,
	auth_pass:     [128]u8,
	auth_pass_len: int,
	mail_count:    int,
	mail_from:     [256]u8,
	mail_from_len: int,
	mail_size:     u64,
	mail_has_size: bool,
	rcpt_count:    int,
	rcpt_all:      [1024]u8,
	rcpt_all_len:  int,
	msg_count:     int,
	msg:           [16384]u8,
	msg_len:       int,
}
@(private)
cap_append :: proc(dst: []u8, length: ^int, src: []u8) {
	n := min(len(dst) - length^, len(src))
	copy(dst[length^:length^ + n], src[:n])
	length^ += n
}
@(private)
cap_auth :: proc(ud: rawptr, username, password: string) -> bool {
	c := cast(^Capture)ud
	c.auth_calls += 1
	c.auth_user_len = 0
	cap_append(c.auth_user[:], &c.auth_user_len, transmute([]u8)username)
	c.auth_pass_len = 0
	cap_append(c.auth_pass[:], &c.auth_pass_len, transmute([]u8)password)
	return true
}
@(private)
cap_mail_from :: proc(ud: rawptr, from: string, size: u64, has_size: bool) -> bool {
	c := cast(^Capture)ud
	c.mail_count += 1
	c.mail_from_len = 0
	cap_append(c.mail_from[:], &c.mail_from_len, transmute([]u8)from)
	c.mail_size = size
	c.mail_has_size = has_size
	return true
}
@(private)
cap_rcpt_to :: proc(ud: rawptr, to: string) -> bool {
	c := cast(^Capture)ud
	if c.rcpt_count > 0 { cap_append(c.rcpt_all[:], &c.rcpt_all_len, transmute([]u8)string(",")) }
	cap_append(c.rcpt_all[:], &c.rcpt_all_len, transmute([]u8)to)
	c.rcpt_count += 1
	return true
}
@(private)
cap_message :: proc(ud: rawptr, from: string, recipients: []string, data: []u8) -> bool {
	_ = from
	_ = recipients
	c := cast(^Capture)ud
	c.msg_count += 1
	c.msg_len = 0
	cap_append(c.msg[:], &c.msg_len, data)
	return true
}
@(private)
test_callbacks :: proc(cap: ^Capture) -> Server_Callbacks {
	return Server_Callbacks{
		user_data = cap,
		on_auth = cap_auth,
		on_mail_from = cap_mail_from,
		on_rcpt_to = cap_rcpt_to,
		on_message = cap_message,
	}
}
@(private)
init_session :: proc(t: ^testing.T, s: ^Server_Session, opts: Server_Options, cbs: Server_Callbacks) -> bool {
	if e := server_session_init(s, opts, cbs); e != .None {
		testing.expect_value(t, e, Error.None)
		return false
	}
	return true
}
@(private)
feed_str :: proc(t: ^testing.T, s: ^Server_Session, text: string) -> int {
	used, err := server_session_feed(s, transmute([]u8)text)
	testing.expect_value(t, err, Error.None)
	return used
}
@(private)
expect_out :: proc(t: ^testing.T, s: ^Server_Session, want: string) {
	testing.expect_value(t, transmute(string)s.out[:], want)
	clear(&s.out)
}
@(private)
expect_out_has :: proc(t: ^testing.T, s: ^Server_Session, want: string) {
	expect_contains(t, transmute(string)s.out[:], want)
	clear(&s.out)
}
@(private)
cmd_exact :: proc(t: ^testing.T, s: ^Server_Session, text, want: string) {
	feed_str(t, s, text)
	expect_out(t, s, want)
}
@(private)
cmd_has :: proc(t: ^testing.T, s: ^Server_Session, text, want: string) {
	feed_str(t, s, text)
	expect_out_has(t, s, want)
}
@(test)
test_server_session_auth_and_pipelining :: proc(t: ^testing.T) {
	cap: Capture
	cbs := test_callbacks(&cap)
	s: Server_Session
	if !init_session(t, &s, Server_Options{}, cbs) { return }
	defer server_session_destroy(&s)
	expect_out_has(t, &s, "220 ")
	EHLO :: "EHLO client.example\r\n"
	feed_str(t, &s, EHLO)
	ehlo_out := transmute(string)s.out[:]
	expect_contains(t, ehlo_out, "250-")
	expect_contains(t, ehlo_out, "PIPELINING")
	expect_contains(t, ehlo_out, "AUTH PLAIN LOGIN")
	expect_contains(t, ehlo_out, "SIZE ")
	clear(&s.out)
	auth := "AUTH PLAIN AGFsaWNlAHNlY3JldA==\r\n"
	testing.expect_value(t, feed_str(t, &s, auth), len(auth))
	expect_out_has(t, &s, "235 ")
	testing.expect_value(t, cap.auth_calls, 1)
	testing.expect_value(t, transmute(string)cap.auth_user[:cap.auth_user_len], "alice")
	testing.expect_value(t, transmute(string)cap.auth_pass[:cap.auth_pass_len], "secret")
	// LOGIN with split lines and one-byte password chunks.
	cap = {}
	s2: Server_Session
	if !init_session(t, &s2, Server_Options{}, cbs) { return }
	defer server_session_destroy(&s2)
	clear(&s2.out)
	feed_str(t, &s2, EHLO)
	clear(&s2.out)
	cmd_exact(t, &s2, "AUTH LOGIN\r\n", "334 VXNlcm5hbWU6\r\n")
	feed_str(t, &s2, "Ym9i")
	testing.expect_value(t, len(s2.out), 0)
	feed_str(t, &s2, "\r\n")
	testing.expect_value(t, transmute(string)s2.out[:], "334 UGFzc3dvcmQ6\r\n")
	clear(&s2.out)
	pw := "cHc=\r\n"
	for i in 0 ..< len(pw) { feed_str(t, &s2, pw[i:i + 1]) }
	testing.expect_value(t, transmute(string)s2.out[:], "235 2.7.0 Authentication successful\r\n")
	testing.expect_value(t, transmute(string)cap.auth_user[:cap.auth_user_len], "bob")
	testing.expect_value(t, transmute(string)cap.auth_pass[:cap.auth_pass_len], "pw")
	// Pipelined MAIL/RCPT/DATA, then DATA plus QUIT in one feed.
	cap = {}
	s3: Server_Session
	if !init_session(t, &s3, Server_Options{}, cbs) { return }
	defer server_session_destroy(&s3)
	clear(&s3.out)
	feed_str(t, &s3, EHLO)
	clear(&s3.out)
	pipe := "MAIL FROM:<a@b>\r\nRCPT TO:<c@d>\r\nRCPT TO:<e@f>\r\nDATA\r\n"
	testing.expect_value(t, feed_str(t, &s3, pipe), len(pipe))
	expect_out(t, &s3, "250 2.1.0 OK\r\n250 2.1.5 OK\r\n250 2.1.5 OK\r\n354 End data with <CR><LF>.<CR><LF>\r\n")
	body := "Subject: x\r\n\r\n..dot\r\nbody\r\n.\r\nQUIT\r\n"
	testing.expect_value(t, feed_str(t, &s3, body), len(body))
	testing.expect_value(t, transmute(string)s3.out[:], "250 2.0.0 OK: queued\r\n221 2.0.0 Bye\r\n")
	testing.expect(t, s3.closed)
	testing.expect_value(t, cap.rcpt_count, 2)
	testing.expect_value(t, transmute(string)cap.rcpt_all[:cap.rcpt_all_len], "c@d,e@f")
	testing.expect_value(t, cap.msg_count, 1)
	expect_contains(t, transmute(string)cap.msg[:cap.msg_len], "\r\n.dot\r\nbody\r\n")
}
@(test)
test_server_session_limits_and_order :: proc(t: ^testing.T) {
	cap: Capture
	cbs := test_callbacks(&cap)
	s: Server_Session
	if !init_session(t, &s, Server_Options{max_message_bytes = 32, max_recipients = 2}, cbs) { return }
	defer server_session_destroy(&s)
	clear(&s.out)
	for bad in ([3]string{"RCPT TO:<x@y>\r\n", "DATA\r\n", "MAIL FROM:<a@b>\r\n"}) {
		cmd_has(t, &s, bad, "503 ")
	}
	feed_str(t, &s, "EHLO h\r\n")
	clear(&s.out)
	cmd_has(t, &s, "DATA\r\n", "503 ")
	cmd_has(t, &s, "MAIL FROM:<a@b> SIZE=100\r\n", "552 ")
	cmd_exact(t, &s, "MAIL FROM:<a@b> SIZE=10\r\n", "250 2.1.0 OK\r\n")
	testing.expect_value(t, cap.mail_has_size, true)
	testing.expect_value(t, cap.mail_size, u64(10))
	cmd_has(t, &s, "DATA\r\n", "503 ")
	cmd_has(t, &s, "RCPT TO:<x@y>\r\n", "250 ")
	cmd_has(t, &s, "RCPT TO:<z@w>\r\n", "250 ")
	cmd_has(t, &s, "RCPT TO:<t@u>\r\n", "452 ")
	cmd_has(t, &s, "RSET\r\n", "250 ")
	cmd_has(t, &s, "RCPT TO:<x@y>\r\n", "503 ")
	cmd_has(t, &s, "NOOP\r\n", "250 ")
	cmd_has(t, &s, "VRFY someone\r\n", "252 ")
	cmd_has(t, &s, "BOGUS\r\n", "500 ")
	feed_str(t, &s, "MAIL FROM:<a@b>\r\n")
	clear(&s.out)
	feed_str(t, &s, "RCPT TO:<x@y>\r\n")
	clear(&s.out)
	cmd_has(t, &s, "DATA\r\n", "354 ")
	big := make([dynamic]u8, 0, 64, context.allocator)
	defer delete(big)
	for _ in 0 ..< 20 { _ = append(&big, ..transmute([]u8)string("1234567890")) }
	_ = append(&big, ..transmute([]u8)string("\r\n.\r\n"))
	feed_bytes(t, &s, big[:])
	expect_out_has(t, &s, "552 ")
	testing.expect_value(t, cap.msg_count, 0)
	cmd_has(t, &s, "MAIL FROM:<n@m>\r\n", "250 ")
}
@(private)
feed_bytes :: proc(t: ^testing.T, s: ^Server_Session, data: []u8) -> int {
	used, err := server_session_feed(s, data)
	testing.expect_value(t, err, Error.None)
	return used
}
@(private)
Test_Server :: struct {
	t:         ^testing.T,
	srv:       Server,
	options:   Server_Options,
	callbacks: Server_Callbacks,
	allocator: mem.Allocator,
	port:      int,
	init_err:  loop.Error,
	run_err:   loop.Error,
	ready:     u32,
	thread:    ^thread.Thread,
}
@(private)
test_server_worker :: proc(data: rawptr) {
	ts := cast(^Test_Server)data
	alloc := ts.allocator
	if alloc.procedure == nil { alloc = context.allocator }
	ts.init_err = server_init(&ts.srv, ts.options, ts.callbacks, alloc)
	if ts.init_err == .None {
		ts.init_err = server_listen(&ts.srv, net.Endpoint{address = net.IP4_Loopback, port = 0})
	}
	if ts.init_err == .None {
		port, perr := server_local_port(&ts.srv)
		if perr != .None { ts.init_err = perr } else { ts.port = port }
	}
	// Seq_cst publish: ts.init_err and ts.port are visible after ready == 1.
	sync.atomic_store(&ts.ready, u32(1))
	if ts.init_err == .None { ts.run_err = server_run(&ts.srv) }
	server_destroy(&ts.srv)
}
@(private)
start_test_server :: proc(t: ^testing.T, ts: ^Test_Server, options: Server_Options, cbs: Server_Callbacks, allocator := context.allocator) -> bool {
	ts^ = Test_Server{t = t, options = options, callbacks = cbs, allocator = allocator}
	ts.thread = thread.create_and_start_with_data(cast(rawptr)ts, test_server_worker)
	if ts.thread == nil {
		testing.expectf(t, false, "could not start server thread")
		return false
	}
	start := time.tick_now()
	for sync.atomic_load(&ts.ready) == 0 {
		if time.tick_diff(start, time.tick_now()) > 5 * time.Second {
			testing.expectf(t, false, "server did not become ready")
			return false
		}
		time.sleep(time.Millisecond)
	}
	if ts.init_err != .None {
		testing.expectf(t, ts.init_err == .None, "server setup failed: %v", ts.init_err)
		thread.join(ts.thread)
		thread.destroy(ts.thread)
		ts.thread = nil
		return false
	}
	return true
}
@(private)
stop_test_server :: proc(ts: ^Test_Server) {
	if ts.thread == nil { return }
	_ = server_stop(&ts.srv)
	thread.join(ts.thread)
	thread.destroy(ts.thread)
	ts.thread = nil
	testing.expect_value(ts.t, ts.run_err, loop.Error.None)
}
@(test)
test_loopback_send_mail_and_no_leaks :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)
	cap: Capture
	cbs := test_callbacks(&cap)
	ts: Test_Server
	if !start_test_server(t, &ts, Server_Options{}, cbs, allocator) { return }
	msg := Message{
		from      = "sender@example.com",
		to        = []string{"to@example.com"},
		cc        = []string{"cc@example.com"},
		bcc       = []string{"bcc@example.com"},
		subject   = "Loopback 世界",
		text_body = ".dot line\r\n..two\r\nnormal\r\n",
		html_body = "<p>html body</p>",
		attachments = []Attachment{
			{filename = "note.txt", content_type = "text/plain", data = transmute([]u8)string("Attachment payload 123")},
		},
	}
	cfg := Config{
		host = "127.0.0.1",
		port = u16(ts.port),
		username = "alice",
		password = "secret",
		helo_domain = "client.test",
		tls_mode = .None,
		timeout_ms = 5000,
		allow_insecure_auth = true,
	}
	unsafe := cfg
	unsafe.allow_insecure_auth = false
	testing.expect_value(t, send_mail(unsafe, msg, allocator), Error.Tls_Required)
	testing.expect_value(t, send_mail(cfg, msg, allocator), Error.None)
	stop_test_server(&ts)
	testing.expect_value(t, cap.auth_calls, 1)
	testing.expect_value(t, transmute(string)cap.auth_user[:cap.auth_user_len], "alice")
	testing.expect_value(t, transmute(string)cap.auth_pass[:cap.auth_pass_len], "secret")
	testing.expect_value(t, cap.mail_count, 1)
	testing.expect_value(t, transmute(string)cap.mail_from[:cap.mail_from_len], "sender@example.com")
	testing.expect_value(t, cap.rcpt_count, 3)
	testing.expect_value(t, transmute(string)cap.rcpt_all[:cap.rcpt_all_len], "to@example.com,cc@example.com,bcc@example.com")
	testing.expect_value(t, cap.msg_count, 1)
	body := transmute(string)cap.msg[:cap.msg_len]
	expect_contains(t, body, "Content-Type: multipart/mixed; boundary=")
	expect_contains(t, body, "From: <sender@example.com>\r\n")
	expect_contains(t, body, "Subject: =?UTF-8?B?")
	expect_contains(t, body, "\r\n.dot line\r\n..two\r\nnormal\r\n")
	expect_contains(t, body, "<p>html body</p>")
	expect_contains(t, body, "Content-Disposition: attachment; filename=\"note.txt\"\r\n")
	expect_contains(t, body, "QXR0YWNobWVudCBwYXlsb2FkIDEyMw==\r\n")
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, track.total_allocation_count, track.total_free_count)
}
