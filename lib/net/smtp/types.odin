package smtp

import "core:encoding/base64"

// Header is one extra RFC 5322 header, appended in order by build_mime.
Header :: struct {
	name:  string,
	value: string,
}

// Attachment is one MIME attachment carried by Message.
Attachment :: struct {
	filename:     string,
	content_type: string,
	data:         []u8,
	inline_cid:   string,
}

// Message is an email with envelope recipients and its MIME body parts.
Message :: struct {
	from:        string,
	to:          []string,
	cc:          []string,
	bcc:         []string,
	reply_to:    string,
	subject:     string,
	text_body:   string,
	html_body:   string,
	headers:     []Header,
	attachments: []Attachment,
}

// Tls_Mode selects the transport security used by the mailer client.
Tls_Mode :: enum u8 {
	StartTLS,
	Implicit_TLS,
	None,
}

// Error is shared by the mailer, the MIME builder and the server core.
Error :: enum u8 {
	None,
	Invalid_Argument,
	Header_Injection,
	Protocol_Error,
	Auth_Failed,
	Tls_Required,
	Tls_Error,
	Rejected_Sender,
	Rejected_Recipient,
	Message_Too_Large,
	Io_Error,
	Timeout,
	Closed,
	Out_Of_Memory,
}

// Config configures the mailer client. A zero port picks 465/587/25 by mode.
Config :: struct {
	host:               string,
	port:               u16,
	username:           string,
	password:           string,
	helo_domain:        string,
	tls_mode:           Tls_Mode,
	timeout_ms:         i64,
	allow_insecure_auth: bool,
}

DEFAULT_TIMEOUT_MS :: i64(30_000)
DEFAULT_HELO_DOMAIN :: "localhost"
DEFAULT_SERVER_HOSTNAME :: "onaz.smtp"
DEFAULT_MAX_MESSAGE_BYTES :: 16 * 1024 * 1024
DEFAULT_MAX_RECIPIENTS :: 100
DEFAULT_MAX_COMMAND_BYTES :: 8192
DEFAULT_SERVER_CAPACITY :: 4096
DEFAULT_MAX_BACKPRESSURE :: 64 * 1024
DEFAULT_MAX_OUTPUT_BYTES :: 64 * 1024

@(private)
append_raw_bytes :: proc(dst: ^[dynamic]u8, data: []u8) -> Error {
	if len(data) == 0 {
		return .None
	}
	if dst == nil {
		return .Invalid_Argument
	}
	if _, err := append(dst, ..data); err != nil {
		return .Out_Of_Memory
	}
	return .None
}

@(private)
append_raw_string :: proc(dst: ^[dynamic]u8, s: string) -> Error {
	return append_raw_bytes(dst, transmute([]u8)s)
}

@(private)
append_raw_byte :: proc(dst: ^[dynamic]u8, b: u8) -> Error {
	if dst == nil {
		return .Invalid_Argument
	}
	if _, err := append(dst, b); err != nil {
		return .Out_Of_Memory
	}
	return .None
}

// has_crlf reports whether s contains CR or LF, which would inject a header.
@(private)
has_crlf :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] == '\r' || s[i] == '\n' {
			return true
		}
	}
	return false
}

// validate_address rejects empty addresses and CR/LF command/header injection.
@(private)
validate_address :: proc(s: string) -> Error {
	if len(s) == 0 {
		return .Invalid_Argument
	}
	if has_crlf(s) {
		return .Header_Injection
	}
	return .None
}

// ascii_lower returns the lowercase form of an ASCII byte.
@(private)
ascii_lower :: proc(b: u8) -> u8 {
	if b >= 'A' && b <= 'Z' {
		return b + 32
	}
	return b
}

// eq_ignore_case compares two strings as ASCII, case-insensitively.
@(private)
eq_ignore_case :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if ascii_lower(a[i]) != ascii_lower(b[i]) {
			return false
		}
	}
	return true
}

// parse_u64_dec parses a strict base-10 unsigned 64-bit value.
@(private)
parse_u64_dec :: proc(s: string) -> (u64, bool) {
	if len(s) == 0 {
		return 0, false
	}
	value: u64
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		d := u64(c - '0')
		if value > (max(u64) - d) / 10 {
			return 0, false
		}
		value = value * 10 + d
	}
	return value, true
}

// starts_with_ignore_case reports whether s starts with the lowercase prefix.
@(private)
starts_with_ignore_case :: proc(s, prefix: string) -> bool {
	if len(s) < len(prefix) {
		return false
	}
	for i in 0 ..< len(prefix) {
		if ascii_lower(s[i]) != ascii_lower(prefix[i]) {
			return false
		}
	}
	return true
}

// Server callbacks are synchronous and borrow string/slice arguments only
// for the duration of the call; copy anything kept past return.
Server_Auth_Proc :: proc(user_data: rawptr, username, password: string) -> bool
Server_Mail_From_Proc :: proc(user_data: rawptr, from: string, size: u64, has_size: bool) -> bool
Server_Rcpt_To_Proc :: proc(user_data: rawptr, to: string) -> bool
Server_Message_Proc :: proc(user_data: rawptr, from: string, recipients: []string, data: []u8) -> bool

Server_Callbacks :: struct {
	user_data:    rawptr,
	on_auth:      Server_Auth_Proc,
	on_mail_from: Server_Mail_From_Proc,
	on_rcpt_to:   Server_Rcpt_To_Proc,
	on_message:   Server_Message_Proc,
}

Server_Options :: struct {
	hostname:          string,
	max_message_bytes: int,
	max_recipients:    int,
	max_command_bytes: int,
	enable_starttls:   bool,
	capacity:          int,
	max_backpressure:  int,
	max_output_bytes:  int,
}

@(private)
normalize_server_options :: proc(raw: Server_Options) -> (out: Server_Options, ok: bool) {
	out = raw
	if len(out.hostname) == 0 { out.hostname = DEFAULT_SERVER_HOSTNAME }
	if has_crlf(out.hostname) { return out, false }
	if out.max_message_bytes <= 0 { out.max_message_bytes = DEFAULT_MAX_MESSAGE_BYTES }
	if out.max_recipients <= 0 { out.max_recipients = DEFAULT_MAX_RECIPIENTS }
	if out.max_command_bytes <= 0 { out.max_command_bytes = DEFAULT_MAX_COMMAND_BYTES }
	if out.capacity <= 0 { out.capacity = DEFAULT_SERVER_CAPACITY }
	if out.max_backpressure < 0 { return out, false }
	if out.max_backpressure == 0 { out.max_backpressure = DEFAULT_MAX_BACKPRESSURE }
	if out.max_output_bytes <= 0 { out.max_output_bytes = DEFAULT_MAX_OUTPUT_BYTES }
	return out, true
}

@(private)
trim_spaces :: proc(s: string) -> string {
	i := 0
	for i < len(s) && (s[i] == ' ' || s[i] == '\t') { i += 1 }
	return s[i:]
}

@(private)
parse_path :: proc(rest: string) -> (addr, params: string, ok: bool) {
	r := trim_spaces(rest)
	if len(r) == 0 { return "", "", false }
	if r[0] == '<' {
		j := 1
		for j < len(r) && r[j] != '>' { j += 1 }
		if j >= len(r) { return "", "", false }
		return r[1:j], trim_spaces(r[j + 1:]), true
	}
	j := 0
	for j < len(r) && r[j] != ' ' && r[j] != '\t' { j += 1 }
	return r[:j], trim_spaces(r[j:]), true
}

@(private)
parse_mail_params :: proc(params: string) -> (size: u64, has_size: bool, ok: bool) {
	rest := trim_spaces(params)
	for len(rest) > 0 {
		j := 0
		for j < len(rest) && rest[j] != ' ' && rest[j] != '\t' { j += 1 }
		tok := rest[:j]
		if starts_with_ignore_case(tok, "SIZE=") {
			value, vok := parse_u64_dec(tok[5:])
			if !vok { return 0, false, false }
			size = value
			has_size = true
		}
		rest = trim_spaces(rest[j:])
	}
	return size, has_size, true
}

@(private)
reply_add :: proc(s: ^Server_Session, text: string) {
	if s.reply_err == .None { s.reply_err = append_raw_string(&s.out, text) }
}

@(private)
reply_parts :: proc(s: ^Server_Session, parts: ..string) {
	if s.reply_err != .None { return }
	for p in parts {
		s.reply_err = append_raw_string(&s.out, p)
		if s.reply_err != .None { return }
	}
}

@(private)
reply_add_u64 :: proc(s: ^Server_Session, value: u64) {
	if s.reply_err == .None { s.reply_err = append_u64_dec(&s.out, value) }
}

@(private)
syntax_error :: proc(s: ^Server_Session) {
	reply_add(s, "500 5.5.2 Error: bad syntax\r\n")
	s.closed = true
}

@(private)
line_too_long :: proc(s: ^Server_Session) {
	reply_add(s, "500 5.5.2 Line too long\r\n")
	s.closed = true
}

@(private)
reset_transaction :: proc(s: ^Server_Session) {
	if len(s.from) > 0 {
		delete(s.from, s.allocator)
		s.from = ""
	}
	for r in s.recipients { delete(r, s.allocator) }
	clear(&s.recipients)
	clear(&s.message)
	s.unstuffer = {}
	s.discard_data = false
	s.mail_set = false
}

@(private)
decode_b64_line :: proc(line: []u8, dst: ^[dynamic]u8) -> bool {
	clear(dst)
	text := transmute(string)line
	out_len, oerr := base64.decoded_len(text, base64.DEC_TABLE)
	if oerr != .None { return false }
	if out_len == 0 { return true }
	if rerr := resize(dst, out_len); rerr != nil { return false }
	decoded, derr := base64.decode_into_buf(dst[:], text, base64.DEC_TABLE)
	return derr == nil && len(decoded) == out_len
}

@(private)
auth_finish :: proc(s: ^Server_Session, username, password: string) {
	ok := s.callbacks.on_auth != nil &&
		s.callbacks.on_auth(s.callbacks.user_data, username, password)
	if ok { s.authenticated = true }
	reply_add(s, "235 2.7.0 Authentication successful\r\n" if ok else "535 5.7.8 Authentication credentials invalid\r\n")
}

@(private)
auth_plain_payload :: proc(s: ^Server_Session) {
	nul1 := -1
	nul2 := -1
	for i in 0 ..< len(s.auth_buf) {
		if s.auth_buf[i] == 0 {
			if nul1 < 0 {
				nul1 = i
			} else {
				nul2 = i
				break
			}
		}
	}
	if nul1 < 0 || nul2 < 0 {
		reply_add(s, "501 5.5.2 Invalid AUTH PLAIN response\r\n")
		clear(&s.auth_buf)
		return
	}
	if s.callbacks.on_auth != nil {
		auth_finish(s, transmute(string)s.auth_buf[nul1 + 1:nul2], transmute(string)s.auth_buf[nul2 + 1:])
	} else {
		reply_add(s, "535 5.7.8 Authentication credentials invalid\r\n")
	}
	clear(&s.auth_buf)
}
