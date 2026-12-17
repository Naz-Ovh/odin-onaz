package smtp
import "base:runtime"
import "core:crypto/tls"
import "core:mem"
import "core:net"
import "core:time"
import "onaz:net/dial"
@(private)
MAX_REPLY_BYTES :: 256 * 1024
@(private)
Client_Caps :: struct {
	starttls:   bool,
	auth_plain: bool,
	auth_login: bool,
	pipelining: bool,
	eightbit:   bool,
	has_size:   bool,
	size_limit: u64,
}
// Client is a reusable blocking SMTP session. Zero value is closed; connect
// binds an allocator and must be paired with client_quit or client_close.
Client :: struct {
	cfg:        Config,
	allocator:  mem.Allocator,
	tcp:        net.TCP_Socket,
	tls:        tls.Socket,
	has_tcp:    bool,
	tls_active: bool,
	connected:  bool,
	eof:        bool,
	caps:       Client_Caps,
	reply:      [dynamic]u8,
	reply_pos:  int,
	last_start: int,
	last_end:   int,
	out:        [dynamic]u8,
	mime:       [dynamic]u8,
	stuffed:    [dynamic]u8,
}
@(private)
normalize_config :: proc(cfg: Config) -> (out: Config, port: int, err: Error) {
	out = cfg
	if len(out.host) == 0 || has_crlf(out.host) || has_crlf(out.username) ||
	   has_crlf(out.password) || has_crlf(out.helo_domain) {
		return out, 0, .Invalid_Argument
	}
	if len(out.helo_domain) == 0 { out.helo_domain = DEFAULT_HELO_DOMAIN }
	if len(out.password) > 0 && len(out.username) == 0 { return out, 0, .Invalid_Argument }
	if out.timeout_ms <= 0 { out.timeout_ms = DEFAULT_TIMEOUT_MS }
	port = int(cfg.port)
	if port == 0 {
		port = 465 if cfg.tls_mode == .Implicit_TLS else 587 if cfg.tls_mode == .StartTLS else 25
	}
	if port < 1 || port > 65535 { return out, 0, .Invalid_Argument }
	if (len(out.username) > 0 || len(out.password) > 0) &&
	   out.tls_mode == .None && !out.allow_insecure_auth {
		return out, 0, .Tls_Required
	}
	return out, port, .None
}
@(private)
map_tls_error :: proc(err: tls.Error) -> Error {
	if err == nil { return .None }
	#partial switch e in err {
	case net.TCP_Send_Error:
		if e == .Timeout || e == .Would_Block { return .Timeout }
		if e == .Connection_Closed || e == .Not_Connected { return .Closed }
	case net.TCP_Recv_Error:
		if e == .Timeout || e == .Would_Block { return .Timeout }
		if e == .Connection_Closed || e == .Not_Connected { return .Closed }
	case tls.Protocol_Error:
		if e == .Close_Notify { return .Closed }
		return .Tls_Error
	case runtime.Allocator_Error:
		return .Out_Of_Memory
	}
	return .Io_Error
}
@(private)
map_send_error :: proc(err: net.TCP_Send_Error) -> Error {
	#partial switch err {
	case .None: return .None
	case .Timeout, .Would_Block: return .Timeout
	case .Connection_Closed, .Not_Connected: return .Closed
	}
	return .Io_Error
}
@(private)
map_recv_error :: proc(err: net.TCP_Recv_Error) -> Error {
	#partial switch err {
	case .None: return .None
	case .Timeout, .Would_Block: return .Timeout
	case .Connection_Closed, .Not_Connected: return .Closed
	}
	return .Io_Error
}
@(private)
map_dial_error :: proc(err: dial.Dial_Error) -> Error {
	#partial switch err {
	case .None: return .None
	case .Timed_Out: return .Timeout
	case .Invalid: return .Invalid_Argument
	}
	return .Io_Error
}
@(private)
client_write_all :: proc(c: ^Client, data: []u8) -> Error {
	off := 0
	for off < len(data) {
		if c.tls_active {
			n, terr := tls.send(&c.tls, data[off:])
			if terr != nil { return map_tls_error(terr) }
			if n <= 0 { return .Closed }
			off += n
		} else {
			n, nerr := net.send_tcp(c.tcp, data[off:])
			if nerr != .None { return map_send_error(nerr) }
			if n <= 0 { return .Closed }
			off += n
		}
	}
	return .None
}
@(private)
client_read_some :: proc(c: ^Client, buf: []u8) -> (n: int, err: Error) {
	if c.eof { return 0, .Closed }
	if c.tls_active {
		count, terr := tls.recv(&c.tls, buf)
		if terr != nil {
			me := map_tls_error(terr)
			if me == .Closed { c.eof = true }
			if count > 0 && me == .Closed { return count, .None }
			return count, me if count == 0 else .None
		}
		if count == 0 {
			c.eof = true
			return 0, .Closed
		}
		return count, .None
	}
	count, nerr := net.recv_tcp(c.tcp, buf)
	if nerr != .None {
		me := map_recv_error(nerr)
		if me == .Closed { c.eof = true }
		return count, me
	}
	if count == 0 {
		c.eof = true
		return 0, .Closed
	}
	return count, .None
}
@(private)
client_read_reply :: proc(c: ^Client, out: ^Reply) -> Error {
	if c == nil || out == nil { return .Invalid_Argument }
	if c.reply_pos == len(c.reply) {
		clear(&c.reply)
		c.reply_pos = 0
	}
	for {
		if c.reply_pos < len(c.reply) {
			r: Reply
			st := parse_reply(c.reply[c.reply_pos:], &r)
			if st == .Complete {
				start := c.reply_pos
				c.reply_pos += r.consumed
				c.last_start = start
				c.last_end = c.reply_pos
				out^ = r
				return .None
			}
			if st == .Invalid { return .Protocol_Error }
		}
		if len(c.reply) >= MAX_REPLY_BYTES { return .Protocol_Error }
		old_len := len(c.reply)
		if rerr := resize(&c.reply, old_len + 4096); rerr != nil { return .Out_Of_Memory }
		n, err := client_read_some(c, c.reply[old_len:old_len + 4096])
		if err != .None {
			_ = resize(&c.reply, old_len)
			return err
		}
		_ = resize(&c.reply, old_len + n)
	}
}
@(private)
client_read_code :: proc(c: ^Client) -> (code: u16, err: Error) {
	r: Reply
	client_read_reply(c, &r) or_return
	return r.code, .None
}
@(private)
client_write_parts :: proc(c: ^Client, parts: ..string) -> Error {
	clear(&c.out)
	for p in parts { append_raw_string(&c.out, p) or_return }
	return client_write_all(c, c.out[:])
}
@(private)
ext_name_is :: proc(text, name: string) -> bool {
	if len(text) < len(name) || !eq_ignore_case(text[:len(name)], name) { return false }
	return len(text) == len(name) || text[len(name)] == ' ' || text[len(name)] == '='
}
@(private)
client_parse_auth_mechs :: proc(c: ^Client, rest: string) {
	i := 0
	for i < len(rest) {
		for i < len(rest) && (rest[i] == ' ' || rest[i] == '\t') { i += 1 }
		start := i
		for i < len(rest) && rest[i] != ' ' && rest[i] != '\t' { i += 1 }
		token := rest[start:i]
		if eq_ignore_case(token, "PLAIN") { c.caps.auth_plain = true }
		else if eq_ignore_case(token, "LOGIN") { c.caps.auth_login = true }
	}
}
@(private)
client_parse_caps :: proc(c: ^Client, raw: []u8) -> Error {
	c.caps = {}
	pos := 0
	line_no := 0
	for pos < len(raw) {
		line: Reply_Line
		if parse_reply_line(raw[pos:], &line) != .Complete { return .Protocol_Error }
		pos += line.consumed
		if line_no == 0 {
			line_no += 1
			continue
		}
		line_no += 1
		text := line.text
		if ext_name_is(text, "STARTTLS") {
			c.caps.starttls = true
		} else if ext_name_is(text, "PIPELINING") {
			c.caps.pipelining = true
		} else if ext_name_is(text, "8BITMIME") {
			c.caps.eightbit = true
		} else if ext_name_is(text, "SIZE") {
			c.caps.has_size = true
			if value, ok := parse_u64_dec(trim_spaces(text[4:])); ok { c.caps.size_limit = value }
		} else if ext_name_is(text, "AUTH") {
			rest := text[4:]
			if len(rest) > 0 && rest[0] == '=' { rest = rest[1:] }
			client_parse_auth_mechs(c, rest)
		}
	}
	return .None
}
@(private)
client_ehlo :: proc(c: ^Client) -> Error {
	client_write_parts(c, "EHLO ", c.cfg.helo_domain, "\r\n") or_return
	r: Reply
	client_read_reply(c, &r) or_return
	if r.code == 250 {
		c.caps = {}
		return client_parse_caps(c, c.reply[c.last_start:c.last_end])
	}
	if r.code == 500 || r.code == 502 || r.code == 504 {
		client_write_parts(c, "HELO ", c.cfg.helo_domain, "\r\n") or_return
		code := client_read_code(c) or_return
		c.caps = {}
		return .None if code == 250 else .Protocol_Error
	}
	return .Protocol_Error
}
@(private)
client_tls_handshake :: proc(c: ^Client) -> Error {
	if tls.client_handshake(&c.tls, c.tcp, c.cfg.host, nil, nil, false, nil, c.allocator) != nil {
		return .Tls_Error
	}
	c.tls_active = true
	return .None
}
@(private)
client_starttls :: proc(c: ^Client) -> Error {
	if !c.caps.starttls { return .Tls_Error }
	client_write_parts(c, "STARTTLS\r\n") or_return
	if (client_read_code(c) or_return) != 220 { return .Tls_Error }
	client_tls_handshake(c) or_return
	clear(&c.reply)
	c.reply_pos = 0
	c.last_start = 0
	c.last_end = 0
	c.caps = {}
	return client_ehlo(c)
}
@(private)
client_send_raw_b64 :: proc(c: ^Client, raw: []u8) -> Error {
	clear(&c.out)
	append_base64_unwrapped(&c.out, raw) or_return
	append_raw_string(&c.out, "\r\n") or_return
	return client_write_all(c, c.out[:])
}
@(private)
client_build_plain :: proc(c: ^Client, user, pass: string) -> Error {
	clear(&c.stuffed)
	append_raw_byte(&c.stuffed, 0) or_return
	append_raw_string(&c.stuffed, user) or_return
	append_raw_byte(&c.stuffed, 0) or_return
	append_raw_string(&c.stuffed, pass) or_return
	clear(&c.out)
	append_raw_string(&c.out, "AUTH PLAIN ") or_return
	append_base64_unwrapped(&c.out, c.stuffed[:]) or_return
	append_raw_string(&c.out, "\r\n") or_return
	return client_write_all(c, c.out[:])
}
@(private)
client_auth_plain :: proc(c: ^Client) -> Error {
	client_build_plain(c, c.cfg.username, c.cfg.password) or_return
	code := client_read_code(c) or_return
	if code == 235 { return .None }
	if code == 334 {
		client_send_raw_b64(c, c.stuffed[:]) or_return
		if (client_read_code(c) or_return) == 235 { return .None }
	}
	return .Auth_Failed
}
@(private)
client_auth_login :: proc(c: ^Client) -> Error {
	client_write_parts(c, "AUTH LOGIN\r\n") or_return
	if (client_read_code(c) or_return) != 334 { return .Auth_Failed }
	client_send_raw_b64(c, transmute([]u8)c.cfg.username) or_return
	if (client_read_code(c) or_return) != 334 { return .Auth_Failed }
	client_send_raw_b64(c, transmute([]u8)c.cfg.password) or_return
	return .None if (client_read_code(c) or_return) == 235 else .Auth_Failed
}
@(private)
client_authenticate :: proc(c: ^Client) -> Error {
	if len(c.cfg.username) == 0 && len(c.cfg.password) == 0 { return .None }
	if !c.tls_active && !c.cfg.allow_insecure_auth { return .Tls_Required }
	if c.caps.auth_plain { return client_auth_plain(c) }
	if c.caps.auth_login { return client_auth_login(c) }
	return .Auth_Failed
}
@(private)
client_open :: proc(c: ^Client, cfg: Config, port: int) -> Error {
	timeout := time.Duration(cfg.timeout_ms) * time.Millisecond
	tcp, derr := dial.dial_host(cfg.host, port, dial.Dial_Options{
		overall_timeout = timeout,
		attempt_timeout = timeout,
	}, c.allocator)
	if derr != .None { return map_dial_error(derr) }
	c.tcp = tcp
	c.has_tcp = true
	if net.set_option(c.tcp, .Receive_Timeout, timeout) != nil { return .Io_Error }
	if net.set_option(c.tcp, .Send_Timeout, timeout) != nil { return .Io_Error }
	if cfg.tls_mode == .Implicit_TLS { return client_tls_handshake(c) }
	return .None
}
// client_connect opens the transport, reads the greeting and runs EHLO,
// STARTTLS and AUTH as configured. On error the client is closed and zeroed.
@(require_results)
client_connect :: proc(c: ^Client, cfg: Config, allocator := context.allocator) -> Error {
	if c == nil || c.connected { return .Invalid_Argument }
	norm, port, verr := normalize_config(cfg)
	if verr != .None { return verr }
	c^ = Client{cfg = norm, allocator = allocator}
	c.reply = make([dynamic]u8, 0, 512, allocator)
	c.out = make([dynamic]u8, 0, 512, allocator)
	c.mime = make([dynamic]u8, 0, 1024, allocator)
	c.stuffed = make([dynamic]u8, 0, 1024, allocator)
	ok := false
	defer if !ok { client_close(c) }
	client_open(c, norm, port) or_return
	if (client_read_code(c) or_return) != 220 { return .Protocol_Error }
	client_ehlo(c) or_return
	if norm.tls_mode == .StartTLS { client_starttls(c) or_return }
	client_authenticate(c) or_return
	c.connected = true
	ok = true
	return .None
}
@(private)
recipient_count :: proc(msg: Message) -> int {
	return len(msg.to) + len(msg.cc) + len(msg.bcc)
}
@(private)
recipient_at :: proc(msg: Message, index: int) -> string {
	if index < len(msg.to) { return msg.to[index] }
	i := index - len(msg.to)
	if i < len(msg.cc) { return msg.cc[i] }
	return msg.bcc[i - len(msg.cc)]
}
@(private)
append_mail_command :: proc(dst: ^[dynamic]u8, from: string, mime_len: int) -> Error {
	append_raw_string(dst, "MAIL FROM:") or_return
	append_address(dst, from) or_return
	append_raw_string(dst, " SIZE=") or_return
	append_u64_dec(dst, u64(mime_len)) or_return
	return append_raw_string(dst, "\r\n")
}
@(private)
append_rcpt_command :: proc(dst: ^[dynamic]u8, to: string) -> Error {
	append_raw_string(dst, "RCPT TO:") or_return
	append_address(dst, to) or_return
	return append_raw_string(dst, "\r\n")
}
@(private)
client_envelope_pipelined :: proc(c: ^Client, msg: Message, count: int) -> Error {
	clear(&c.out)
	append_mail_command(&c.out, msg.from, len(c.mime)) or_return
	for i in 0 ..< count { append_rcpt_command(&c.out, recipient_at(msg, i)) or_return }
	client_write_all(c, c.out[:]) or_return
	if (client_read_code(c) or_return) != 250 {
		for _ in 0 ..< count { _, _ = client_read_code(c) }
		return .Rejected_Sender
	}
	rejected := false
	for _ in 0 ..< count {
		rcode, rerr := client_read_code(c)
		rerr or_return
		if rcode != 250 && rcode != 251 { rejected = true }
	}
	return .Rejected_Recipient if rejected else .None
}
@(private)
client_send_envelope :: proc(c: ^Client, msg: Message, count: int) -> Error {
	if c.caps.pipelining { return client_envelope_pipelined(c, msg, count) }
	clear(&c.out)
	append_mail_command(&c.out, msg.from, len(c.mime)) or_return
	client_write_all(c, c.out[:]) or_return
	if (client_read_code(c) or_return) != 250 { return .Rejected_Sender }
	for i in 0 ..< count {
		clear(&c.out)
		append_rcpt_command(&c.out, recipient_at(msg, i)) or_return
		client_write_all(c, c.out[:]) or_return
		rcode, rerr := client_read_code(c)
		rerr or_return
		if rcode != 250 && rcode != 251 { return .Rejected_Recipient }
	}
	return .None
}
@(private)
client_send_data :: proc(c: ^Client) -> Error {
	client_write_parts(c, "DATA\r\n") or_return
	if (client_read_code(c) or_return) != 354 { return .Protocol_Error }
	clear(&c.stuffed)
	dot_stuff(c.mime[:], &c.stuffed) or_return
	s := c.stuffed[:]
	if len(s) < 2 || s[len(s) - 2] != '\r' || s[len(s) - 1] != '\n' {
		append_raw_string(&c.stuffed, "\r\n") or_return
	}
	append_raw_string(&c.stuffed, ".\r\n") or_return
	client_write_all(c, c.stuffed[:]) or_return
	code := client_read_code(c) or_return
	if code == 552 || code == 523 { return .Message_Too_Large }
	return .None if code == 250 else .Protocol_Error
}
// client_send sends msg over the connected session as one SMTP transaction.
@(require_results)
client_send :: proc(c: ^Client, msg: Message) -> Error {
	if c == nil || !c.connected { return .Closed }
	validate_mime(msg) or_return
	count := recipient_count(msg)
	if count == 0 { return .Invalid_Argument }
	clear(&c.mime)
	build_mime(msg, &c.mime) or_return
	if c.caps.has_size && c.caps.size_limit > 0 && u64(len(c.mime)) > c.caps.size_limit {
		return .Message_Too_Large
	}
	client_send_envelope(c, msg, count) or_return
	return client_send_data(c)
}
@(private)
client_simple :: proc(c: ^Client, command: string, expected: u16) -> Error {
	if c == nil || !c.connected { return .Closed }
	client_write_parts(c, command) or_return
	code := client_read_code(c) or_return
	return .None if code == expected else .Protocol_Error
}
// client_noop sends NOOP and expects a 250 reply.
@(require_results)
client_noop :: proc(c: ^Client) -> Error {
	return client_simple(c, "NOOP\r\n", 250)
}
// client_rset aborts the current mail transaction and expects 250.
@(require_results)
client_rset :: proc(c: ^Client) -> Error {
	return client_simple(c, "RSET\r\n", 250)
}
// client_quit sends QUIT, reads 221 and closes the session.
@(require_results)
client_quit :: proc(c: ^Client) -> Error {
	if c == nil { return .Invalid_Argument }
	if !c.connected {
		client_close(c)
		return .None
	}
	werr := client_write_parts(c, "QUIT\r\n")
	if werr != .None {
		client_close(c)
		return werr
	}
	code, rerr := client_read_code(c)
	client_close(c)
	if rerr != .None { return rerr }
	return .None if code == 221 else .Protocol_Error
}
// client_close closes the socket and releases all client buffers.
client_close :: proc(c: ^Client) {
	if c == nil { return }
	if c.tls_active {
		tls.close(&c.tls)
		c.tls_active = false
		c.has_tcp = false
	} else if c.has_tcp {
		net.close(c.tcp)
		c.has_tcp = false
	}
	c.connected = false
	if c.reply != nil { delete(c.reply) }
	if c.out != nil { delete(c.out) }
	if c.mime != nil { delete(c.mime) }
	if c.stuffed != nil { delete(c.stuffed) }
	c^ = {}
}
// send_mail connects, sends one message and quits using a fresh session.
@(require_results)
send_mail :: proc(cfg: Config, msg: Message, allocator := context.allocator) -> Error {
	c: Client
	client_connect(&c, cfg, allocator) or_return
	if e := client_send(&c, msg); e != .None {
		client_close(&c)
		return e
	}
	if e := client_quit(&c); e != .None {
		client_close(&c)
		return e
	}
	return .None
}
