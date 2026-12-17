package smtp

import "core:mem"
import "core:strings"

@(private)
Session_State :: enum u8 {
	Command,
	Data,
	Auth_Plain,
	Auth_User,
	Auth_Pass,
}

// Server_Session is one sans-I/O SMTP connection state machine. The zero
// value is not initialized; pair server_session_init with destroy. Output
// bytes are appended to out and owned by the session until the driver sends
// and clears them.
Server_Session :: struct {
	options:            Server_Options,
	callbacks:          Server_Callbacks,
	allocator:          mem.Allocator,
	state:              Session_State,
	out:                [dynamic]u8,
	line_buf:           [dynamic]u8,
	message:            [dynamic]u8,
	auth_buf:           [dynamic]u8,
	auth_user:          [dynamic]u8,
	recipients:         [dynamic]string,
	unstuffer:          Dot_Unstuffer,
	from:               string,
	reply_err:          Error,
	greeted:            bool,
	mail_set:           bool,
	authenticated:      bool,
	tls_active:         bool,
	discard_data:       bool,
	starttls_requested: bool,
	closed:             bool,
	list_index:         int,
}

// server_session_init initializes a session and queues its 220 greeting.
@(require_results)
server_session_init :: proc(s: ^Server_Session, options: Server_Options, callbacks: Server_Callbacks, allocator := context.allocator) -> Error {
	if s == nil { return .Invalid_Argument }
	opt, ok := normalize_server_options(options)
	if !ok { return .Invalid_Argument }
	s^ = Server_Session{
		options = opt,
		callbacks = callbacks,
		allocator = allocator,
		list_index = -1,
	}
	s.out = make([dynamic]u8, 0, 128, allocator)
	s.line_buf = make([dynamic]u8, 0, 0, allocator)
	s.message = make([dynamic]u8, 0, 0, allocator)
	s.auth_buf = make([dynamic]u8, 0, 0, allocator)
	s.auth_user = make([dynamic]u8, 0, 0, allocator)
	s.recipients = make([dynamic]string, 0, 0, allocator)
	reply_parts(s, "220 ", opt.hostname, " ESMTP onaz-smtp ready\r\n")
	if s.reply_err != .None {
		e := s.reply_err
		s.reply_err = .None
		server_session_destroy(s)
		return e
	}
	return .None
}

// server_session_destroy releases all session buffers and owned envelope data.
server_session_destroy :: proc(s: ^Server_Session) {
	if s == nil { return }
	reset_transaction(s)
	if s.out != nil { delete(s.out) }
	if s.line_buf != nil { delete(s.line_buf) }
	if s.message != nil { delete(s.message) }
	if s.auth_buf != nil { delete(s.auth_buf) }
	if s.auth_user != nil { delete(s.auth_user) }
	if s.recipients != nil { delete(s.recipients) }
	s^ = {}
}

// server_session_starttls_complete resumes the session after a driver
// performs the TLS handshake prompted by starttls_requested.
server_session_starttls_complete :: proc(s: ^Server_Session) {
	if s == nil { return }
	s.starttls_requested = false
	s.tls_active = true
	s.state = .Command
	s.greeted = false
	s.authenticated = false
	reset_transaction(s)
	clear(&s.line_buf)
}

@(private)
handle_ehlo :: proc(s: ^Server_Session, arg: string, extended: bool) {
	reset_transaction(s)
	s.greeted = true
	s.authenticated = false
	if !extended {
		reply_parts(s, "250 ", s.options.hostname, " Hello ", arg, "\r\n")
		return
	}
	reply_parts(s, "250-", s.options.hostname, " Hello ", arg, "\r\n")
	reply_add(s, "250-PIPELINING\r\n")
	reply_add(s, "250-8BITMIME\r\n")
	has_tls := s.options.enable_starttls && !s.tls_active
	has_auth := s.callbacks.on_auth != nil
	reply_add(s, "250 SIZE " if !has_tls && !has_auth else "250-SIZE ")
	reply_add_u64(s, u64(s.options.max_message_bytes))
	reply_add(s, "\r\n")
	if has_tls {
		reply_add(s, "250-STARTTLS\r\n" if has_auth else "250 STARTTLS\r\n")
	}
	if has_auth { reply_add(s, "250 AUTH PLAIN LOGIN\r\n") }
}

@(private)
handle_mail :: proc(s: ^Server_Session, arg: string, has_arg: bool) {
	if !s.greeted {
		reply_add(s, "503 5.5.1 Bad sequence of commands\r\n")
		return
	}
	if !has_arg {
		reply_add(s, "501 5.5.4 Syntax: MAIL FROM:<address>\r\n")
		return
	}
	if s.mail_set {
		reply_add(s, "503 5.5.1 Nested MAIL command\r\n")
		return
	}
	if !starts_with_ignore_case(arg, "FROM:") {
		reply_add(s, "501 5.5.4 Syntax: MAIL FROM:<address>\r\n")
		return
	}
	addr, params, pok := parse_path(arg[5:])
	if !pok {
		reply_add(s, "501 5.5.4 Syntax: MAIL FROM:<address>\r\n")
		return
	}
	size, has_size, vok := parse_mail_params(params)
	if !vok {
		reply_add(s, "501 5.5.4 Invalid MAIL parameter\r\n")
		return
	}
	if has_size && size > u64(s.options.max_message_bytes) {
		reply_add(s, "552 5.3.4 Message size exceeds fixed maximum message size\r\n")
		return
	}
	if s.callbacks.on_mail_from != nil &&
	   !s.callbacks.on_mail_from(s.callbacks.user_data, addr, size, has_size) {
		reply_add(s, "550 5.1.0 Sender rejected\r\n")
		return
	}
	cloned, cerr := strings.clone(addr, s.allocator)
	if cerr != nil {
		s.reply_err = .Out_Of_Memory
		return
	}
	s.from = cloned
	s.mail_set = true
	reply_add(s, "250 2.1.0 OK\r\n")
}

@(private)
handle_rcpt :: proc(s: ^Server_Session, arg: string, has_arg: bool) {
	if !s.greeted || !s.mail_set {
		reply_add(s, "503 5.5.1 Need MAIL command\r\n")
		return
	}
	if !has_arg {
		reply_add(s, "501 5.5.4 Syntax: RCPT TO:<address>\r\n")
		return
	}
	if len(s.recipients) >= s.options.max_recipients {
		reply_add(s, "452 4.5.3 Too many recipients\r\n")
		return
	}
	if !starts_with_ignore_case(arg, "TO:") {
		reply_add(s, "501 5.5.4 Syntax: RCPT TO:<address>\r\n")
		return
	}
	addr, _, pok := parse_path(arg[3:])
	if !pok || len(addr) == 0 {
		reply_add(s, "501 5.5.4 Syntax: RCPT TO:<address>\r\n")
		return
	}
	if s.callbacks.on_rcpt_to != nil &&
	   !s.callbacks.on_rcpt_to(s.callbacks.user_data, addr) {
		reply_add(s, "550 5.1.1 Recipient rejected\r\n")
		return
	}
	cloned, cerr := strings.clone(addr, s.allocator)
	if cerr != nil {
		s.reply_err = .Out_Of_Memory
		return
	}
	if _, aerr := append(&s.recipients, cloned); aerr != nil {
		delete(cloned, s.allocator)
		s.reply_err = .Out_Of_Memory
		return
	}
	reply_add(s, "250 2.1.5 OK\r\n")
}

@(private)
handle_data :: proc(s: ^Server_Session, has_arg: bool) {
	if !s.mail_set {
		reply_add(s, "503 5.5.1 Need MAIL command\r\n")
		return
	}
	if len(s.recipients) == 0 {
		reply_add(s, "503 5.5.1 Need RCPT command\r\n")
		return
	}
	if has_arg {
		reply_add(s, "501 5.5.4 DATA takes no arguments\r\n")
		return
	}
	clear(&s.message)
	clear(&s.line_buf)
	s.unstuffer = {}
	s.discard_data = false
	s.state = .Data
	reply_add(s, "354 End data with <CR><LF>.<CR><LF>\r\n")
}

@(private)
handle_auth :: proc(s: ^Server_Session, arg: string, has_arg: bool) {
	if s.callbacks.on_auth == nil {
		reply_add(s, "502 5.5.1 Command not implemented\r\n")
		return
	}
	if !s.greeted {
		reply_add(s, "503 5.5.1 Bad sequence of commands\r\n")
		return
	}
	if s.authenticated {
		reply_add(s, "503 5.5.1 Already authenticated\r\n")
		return
	}
	if !has_arg {
		reply_add(s, "501 5.5.4 Syntax: AUTH mechanism\r\n")
		return
	}
	j := 0
	for j < len(arg) && arg[j] != ' ' && arg[j] != '\t' { j += 1 }
	mech := arg[:j]
	rest := trim_spaces(arg[j:])
	if eq_ignore_case(mech, "PLAIN") {
		if len(rest) > 0 {
			if !decode_b64_line(transmute([]u8)rest, &s.auth_buf) {
				reply_add(s, "501 5.5.2 Invalid base64 response\r\n")
				return
			}
			auth_plain_payload(s)
		} else {
			reply_add(s, "334 \r\n")
			s.state = .Auth_Plain
		}
	} else if eq_ignore_case(mech, "LOGIN") {
		if len(rest) > 0 {
			if !decode_b64_line(transmute([]u8)rest, &s.auth_user) {
				reply_add(s, "501 5.5.2 Invalid base64 response\r\n")
				return
			}
			reply_add(s, "334 UGFzc3dvcmQ6\r\n")
			s.state = .Auth_Pass
		} else {
			reply_add(s, "334 VXNlcm5hbWU6\r\n")
			s.state = .Auth_User
		}
	} else {
		reply_add(s, "504 5.5.4 Unrecognized authentication type\r\n")
	}
}

@(private)
process_auth_line :: proc(s: ^Server_Session, line: string) {
	raw := transmute([]u8)line
	switch s.state {
	case .Auth_Plain:
		if !decode_b64_line(raw, &s.auth_buf) {
			reply_add(s, "501 5.5.2 Invalid base64 response\r\n")
			clear(&s.auth_buf)
		} else {
			auth_plain_payload(s)
		}
		s.state = .Command
	case .Auth_User:
		if !decode_b64_line(raw, &s.auth_user) {
			reply_add(s, "501 5.5.2 Invalid base64 response\r\n")
			clear(&s.auth_user)
			s.state = .Command
			return
		}
		reply_add(s, "334 UGFzc3dvcmQ6\r\n")
		s.state = .Auth_Pass
	case .Auth_Pass:
		if !decode_b64_line(raw, &s.auth_buf) {
			reply_add(s, "501 5.5.2 Invalid base64 response\r\n")
		} else {
			auth_finish(s, transmute(string)s.auth_user[:], transmute(string)s.auth_buf[:])
		}
		clear(&s.auth_user)
		clear(&s.auth_buf)
		s.state = .Command
	case .Command, .Data:
	}
}

@(private)
handle_starttls :: proc(s: ^Server_Session) {
	if !s.options.enable_starttls {
		reply_add(s, "502 5.5.1 Command not implemented\r\n")
		return
	}
	if s.tls_active {
		reply_add(s, "503 5.5.1 TLS already active\r\n")
		return
	}
	if s.authenticated {
		reply_add(s, "503 5.5.1 Already authenticated\r\n")
		return
	}
	reset_transaction(s)
	s.greeted = false
	reply_add(s, "220 2.0.0 Ready to start TLS\r\n")
	s.starttls_requested = true
}

@(private)
process_command :: proc(s: ^Server_Session, cmd: Command_Line) {
	verb, arg, has_arg := cmd.verb, cmd.arg, cmd.has_arg
	if eq_ignore_case(verb, "EHLO") {
		if !has_arg {
			reply_add(s, "501 5.5.4 Syntax: EHLO domain\r\n")
			return
		}
		handle_ehlo(s, arg, true)
	} else if eq_ignore_case(verb, "HELO") {
		if !has_arg {
			reply_add(s, "501 5.5.4 Syntax: HELO domain\r\n")
			return
		}
		handle_ehlo(s, arg, false)
	} else if eq_ignore_case(verb, "MAIL") {
		handle_mail(s, arg, has_arg)
	} else if eq_ignore_case(verb, "RCPT") {
		handle_rcpt(s, arg, has_arg)
	} else if eq_ignore_case(verb, "DATA") {
		handle_data(s, has_arg)
	} else if eq_ignore_case(verb, "RSET") {
		reset_transaction(s)
		reply_add(s, "250 2.0.0 Reset state\r\n")
	} else if eq_ignore_case(verb, "NOOP") {
		reply_add(s, "250 2.0.0 OK\r\n")
	} else if eq_ignore_case(verb, "VRFY") {
		reply_add(s, "252 2.0.0 Cannot VRFY user, but will accept message\r\n" if has_arg else "501 5.5.4 Syntax: VRFY address\r\n")
	} else if eq_ignore_case(verb, "AUTH") {
		handle_auth(s, arg, has_arg)
	} else if eq_ignore_case(verb, "STARTTLS") {
		handle_starttls(s)
	} else if eq_ignore_case(verb, "QUIT") {
		reply_add(s, "221 2.0.0 Bye\r\n")
		s.closed = true
	} else {
		reply_add(s, "500 5.5.1 Command unrecognized\r\n")
	}
}

@(private)
feed_data :: proc(s: ^Server_Session, input: []u8, start: int) -> (new_pos: int, need_more: bool, err: Error) {
	pos := start
	if s.discard_data {
		used, done, derr := dot_unstuff_feed(&s.unstuffer, input[pos:], nil)
		if derr != .None { return pos + used, true, derr }
		pos += used
		if done {
			reply_add(s, "552 5.3.4 Message size exceeds fixed maximum message size\r\n")
			reset_transaction(s)
			s.state = .Command
			return pos, false, .None
		}
		return pos, true, .None
	}
	used, done, derr := dot_unstuff_feed(&s.unstuffer, input[pos:], &s.message, s.options.max_message_bytes)
	pos += used
	if derr == .Message_Too_Large {
		s.discard_data = true
		return pos, false, .None
	}
	if derr != .None { return pos, true, derr }
	if !done { return pos, true, .None }
	ok := s.callbacks.on_message == nil ||
		s.callbacks.on_message(s.callbacks.user_data, s.from, s.recipients[:], s.message[:])
	reply_add(s, "250 2.0.0 OK: queued\r\n" if ok else "554 5.7.1 Message rejected\r\n")
	reset_transaction(s)
	s.state = .Command
	return pos, false, .None
}

@(private)
finish_carry_line :: proc(s: ^Server_Session, line: []u8) -> (stop: bool) {
	if s.state == .Command {
		cmd: Command_Line
		if parse_command_impl(line, &cmd) != .Complete {
			syntax_error(s)
			return true
		}
		process_command(s, cmd)
	} else {
		rl: Raw_Line
		if parse_line_raw(line, &rl) != .Complete {
			syntax_error(s)
			return true
		}
		process_auth_line(s, rl.line)
	}
	clear(&s.line_buf)
	return s.closed || s.starttls_requested
}

@(private)
feed_carry :: proc(s: ^Server_Session, input: []u8, start: int) -> (new_pos: int, stop_line: bool, err: Error) {
	pos := start
	max_line := s.options.max_command_bytes
	nl := -1
	for i in pos ..< len(input) {
		if input[i] == '\n' {
			nl = i
			break
		}
	}
	if nl < 0 {
		if len(s.line_buf) + len(input) - pos > max_line {
			line_too_long(s)
			return len(input), true, .None
		}
		if e := append_raw_bytes(&s.line_buf, input[pos:]); e != .None { return len(input), true, e }
		return len(input), false, .None
	}
	take := nl - pos + 1
	if len(s.line_buf) + take > max_line {
		line_too_long(s)
		return pos + take, true, .None
	}
	if e := append_raw_bytes(&s.line_buf, input[pos:pos + take]); e != .None { return pos + take, true, e }
	pos += take
	return pos, finish_carry_line(s, s.line_buf[:]), .None
}

@(private)
feed_direct :: proc(s: ^Server_Session, input: []u8, start: int) -> (new_pos: int, stop_line: bool, err: Error) {
	pos := start
	max_line := s.options.max_command_bytes
	if s.state == .Command {
		cmd: Command_Line
		st := parse_command_impl(input[pos:], &cmd)
		if st == .Complete {
			if cmd.consumed > max_line {
				line_too_long(s)
				return pos + cmd.consumed, true, .None
			}
			pos += cmd.consumed
			process_command(s, cmd)
			return pos, s.closed || s.starttls_requested, .None
		}
		if st == .Invalid {
			syntax_error(s)
			return pos, true, .None
		}
	} else {
		rl: Raw_Line
		st := parse_line_raw(input[pos:], &rl)
		if st == .Complete {
			if rl.consumed > max_line {
				line_too_long(s)
				return pos + rl.consumed, true, .None
			}
			pos += rl.consumed
			process_auth_line(s, rl.line)
			return pos, s.closed || s.starttls_requested, .None
		}
		if st == .Invalid {
			syntax_error(s)
			return pos, true, .None
		}
	}
	if len(input) - pos > max_line {
		line_too_long(s)
		return len(input), true, .None
	}
	if e := append_raw_bytes(&s.line_buf, input[pos:]); e != .None { return len(input), true, e }
	return len(input), false, .None
}

// server_session_feed consumes input, appends replies to out, and returns
// how many input bytes were consumed. It stops early after QUIT or STARTTLS.
@(require_results)
server_session_feed :: proc(s: ^Server_Session, input: []u8) -> (consumed: int, err: Error) {
	if s == nil { return 0, .Invalid_Argument }
	if s.closed || s.starttls_requested { return 0, .None }
	pos := 0
	for pos < len(input) && !s.closed && !s.starttls_requested {
		if s.reply_err != .None { break }
		if s.state == .Data {
			np, more, e := feed_data(s, input, pos)
			pos = np
			if e != .None { return pos, e }
			if more { return pos, .None }
			continue
		}
		np: int
		stop: bool
		e: Error
		if len(s.line_buf) > 0 {
			np, stop, e = feed_carry(s, input, pos)
		} else {
			np, stop, e = feed_direct(s, input, pos)
		}
		pos = np
		if e != .None { return pos, e }
		if stop { break }
	}
	if s.reply_err != .None {
		e := s.reply_err
		s.reply_err = .None
		return pos, e
	}
	return pos, .None
}
