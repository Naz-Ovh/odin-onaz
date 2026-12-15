package http

// Proxy transports for dial: HTTP CONNECT tunnels (with optional
// Basic proxy auth) and SOCKS5 tunnels (no-auth and RFC 1929
// username/password, remote DNS). open_transport is the one place
// that turns a target host:port plus Dial_Options into a connected
// socket within the dial's timeouts: Happy Eyeballs straight to
// the origin when no proxy is configured, or a Happy Eyeballs
// connect to the proxy followed by the tunnel handshake. The
// read/write socket windows are applied before the handshake so
// every proxy byte is bounded by them, and cap reads stay bounded
// regardless (MAX_PROXY_HEAD_BYTES, fixed-size SOCKS5 fields).
// Credentials are written only to the proxy socket: errors are
// bare enum values and nothing here logs.

import "base:runtime"
import "core:encoding/base64"
import "core:net"
import "core:strings"
import "core:time"
import "onaz:net/dial"
import "onaz:net/http/parse"

// MAX_PROXY_HEAD_BYTES caps one CONNECT response head.
MAX_PROXY_HEAD_BYTES :: 16 * 1024

default_proxy_port :: proc "contextless" (kind: Proxy_Kind, port: int) -> int {
	if port != 0 {
		return port
	}
	switch kind {
	case .Http:
		return 80
	case .Socks5:
		return 1080
	case .None:
		return 0
	}
	return 0
}

// proxy_config_valid reports whether options.proxy names a usable
// proxy: both tunnel kinds need a host and a wire-fitting port,
// and SOCKS5 credentials must fit their one-byte length fields.
proxy_config_valid :: proc(proxy: Proxy_Options) -> bool {
	if len(proxy.host) == 0 {
		return false
	}
	if proxy.port < 0 || proxy.port > 0xffff {
		return false
	}
	if proxy.kind == .Socks5 && (len(proxy.username) > 255 || len(proxy.password) > 255) {
		return false
	}
	if strings.contains(proxy.host, " ") {
		return false
	}
	return true
}

// authority_of formats host:port for CONNECT, bracketing a bare
// IPv6 literal host. The result is owned with allocator.
authority_of :: proc(host: string, port: int, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	if strings.contains(host, ":") && !strings.has_prefix(host, "[") {
		strings.write_string(&b, "[")
		strings.write_string(&b, host)
		strings.write_string(&b, "]")
	} else {
		strings.write_string(&b, host)
	}
	strings.write_byte(&b, ':')
	write_u64_to_builder(&b, u64(port))
	return strings.to_string(b)
}

proxy_len_add :: proc "contextless" (total: ^u64, amount: int) -> bool {
	if amount < 0 || u64(amount) > max(u64) - total^ {
		return false
	}
	total^ += u64(amount)
	return true
}

proxy_buf_append :: proc(dst: []u8, at: ^int, data: []u8) -> bool {
	if at^ < 0 || at^ > len(dst) || len(data) > len(dst) - at^ {
		return false
	}
	copy(dst[at^:], data)
	at^ += len(data)
	return true
}

proxy_buf_append_string :: proc(dst: []u8, at: ^int, s: string) -> bool {
	return proxy_buf_append(dst, at, transmute([]u8)s)
}

proxy_buf_append_u64 :: proc(dst: []u8, at: ^int, value: u64) -> bool {
	digits: [20]byte
	n := 0
	v := value
	for {
		digits[n] = byte('0' + v % 10)
		n += 1
		v /= 10
		if v == 0 {
			break
		}
	}
	if at^ < 0 || at^ > len(dst) || n > len(dst) - at^ {
		return false
	}
	for i := n - 1; i >= 0; i -= 1 {
		dst[at^] = digits[i]
		at^ += 1
	}
	return true
}

authority_length :: proc(host: string, port: int) -> int {
	n := len(host) + 1 + u64_decimal_digits(u64(port))
	if strings.contains(host, ":") && !strings.has_prefix(host, "[") {
		n += 2
	}
	return n
}

proxy_buf_append_authority :: proc(dst: []u8, at: ^int, host: string, port: int) -> bool {
	brackets := strings.contains(host, ":") && !strings.has_prefix(host, "[")
	if brackets && !proxy_buf_append_string(dst, at, "[") {
		return false
	}
	if !proxy_buf_append_string(dst, at, host) {
		return false
	}
	if brackets && !proxy_buf_append_string(dst, at, "]") {
		return false
	}
	return proxy_buf_append_string(dst, at, ":") && proxy_buf_append_u64(dst, at, u64(port))
}

// dial_direct_host races host itself (Happy Eyeballs) under the
// connect window and applies the read/write socket windows.
dial_direct_host :: proc(host: string, port: int, connect_timeout: time.Duration, read_timeout: time.Duration, write_timeout: time.Duration, cancel: ^dial.Cancel_Token) -> (net.TCP_Socket, Error) {
	tcp, derr := dial.dial_host(host, port, dial.Dial_Options{
		overall_timeout = connect_timeout,
		attempt_timeout = connect_timeout,
		cancel = cancel,
	})
	if derr != .None {
		return {}, map_dial_error(derr)
	}
	if terr := apply_socket_timeouts(tcp, read_timeout, write_timeout); terr != nil {
		net.close(tcp)
		return {}, terr
	}
	return tcp, nil
}

// open_transport connects to host:port, directly or through
// options.proxy, with timeouts and cancellation applied. On
// failure the socket is closed and an Error returned. TLS, when
// wanted, runs over the returned socket by the caller.
open_transport :: proc(host: string, port: int, connect_timeout: time.Duration, read_timeout: time.Duration, write_timeout: time.Duration, options: Dial_Options, allocator := context.allocator) -> (net.TCP_Socket, Error) {
	proxy := options.proxy
	if proxy.kind == .None {
		return dial_direct_host(host, port, connect_timeout, read_timeout, write_timeout, options.cancel)
	}
	if !proxy_config_valid(proxy) {
		return {}, Http_Error.Bad_Url
	}
	proxy_port := default_proxy_port(proxy.kind, proxy.port)
	tcp, terr := dial_direct_host(proxy.host, proxy_port, connect_timeout, read_timeout, write_timeout, options.cancel)
	if terr != nil {
		return {}, terr
	}
	herr: Error
	switch proxy.kind {
	case .Http:
		herr = proxy_connect_tunnel(tcp, host, port, proxy, options.cancel, allocator)
	case .Socks5:
		herr = proxy_socks5_tunnel(tcp, host, port, proxy, options.cancel)
	case .None:
		herr = Http_Error.Bad_Url
	}
	if herr != nil {
		net.close(tcp)
		return {}, herr
	}
	return tcp, nil
}

// tcp_send_all writes all of data to a proxy socket, mapping a
// socket-window expiry to Timed_Out and honouring cancellation
// between sends.
tcp_send_all :: proc(sock: net.TCP_Socket, data: []byte, cancel: ^dial.Cancel_Token) -> Error {
	sent := 0
	for sent < len(data) {
		if dial.cancel_token_is_cancelled(cancel) {
			return Http_Error.Cancelled
		}
		n, serr := net.send_tcp(sock, data[sent:])
		if serr != nil {
			if serr == .Timeout || serr == .Would_Block {
				return Http_Error.Timed_Out
			}
			return wrap_net_error(net.Network_Error(serr))
		}
		if n <= 0 {
			return Http_Error.Proxy_Protocol
		}
		sent += n
	}
	return nil
}

// tcp_read_exact fills buf from a proxy socket. EOF before buf is
// full is a truncated handshake (Proxy_Protocol); a socket-window
// expiry is Timed_Out. Cancellation is honoured between recvs.
tcp_read_exact :: proc(sock: net.TCP_Socket, buf: []byte, cancel: ^dial.Cancel_Token) -> Error {
	got := 0
	for got < len(buf) {
		if dial.cancel_token_is_cancelled(cancel) {
			return Http_Error.Cancelled
		}
		n, rerr := net.recv_tcp(sock, buf[got:])
		if rerr != nil {
			if rerr == .Timeout || rerr == .Would_Block {
				return Http_Error.Timed_Out
			}
			return wrap_net_error(net.Network_Error(rerr))
		}
		if n == 0 {
			return Http_Error.Proxy_Protocol
		}
		got += n
	}
	return nil
}

// connect_head_prefix_valid reports whether head can still be
// the prefix of a valid CONNECT reply status line:
// HTTP/<digit>.<digit> SP <3 digits>. The tunnel reader checks
// it after every byte, so a malformed reply is classified
// Proxy_Protocol the moment its bytes make a valid reply
// impossible, instead of surfacing whatever transport error
// (a reset after the bytes) happens to arrive next.
// Bytes received that pass this check are a valid prefix, and a
// transport failure there is reported as-is (Connection_Closed).
connect_head_prefix_valid :: proc(head: []byte) -> bool {
	expected := "http/"
	for i in 0 ..< min(len(head), len(expected)) {
		if lower_byte(head[i]) != expected[i] {
			return false
		}
	}
	if len(head) > 5 && (head[5] < '0' || head[5] > '9') {
		return false
	}
	if len(head) > 6 && head[6] != '.' {
		return false
	}
	if len(head) > 7 && (head[7] < '0' || head[7] > '9') {
		return false
	}
	if len(head) > 8 && head[8] != ' ' && head[8] != '\t' {
		return false
	}
	for i in 9 ..< min(len(head), 12) {
		if head[i] < '0' || head[i] > '9' {
			return false
		}
	}
	return true
}

Proxy_Connect_Head :: struct {
	has_creds:   bool,
	raw:         []u8,
	raw_heap:    []u8,
	encoded_len: int,
	head:        []u8,
	head_heap:   []u8,
	head_stack:  [1024]u8,
	raw_stack:   [512]u8,
}

proxy_connect_head_free :: proc(h: ^Proxy_Connect_Head, allocator: runtime.Allocator) {
	if h.raw_heap != nil {
		runtime.delete(h.raw_heap, allocator)
		h.raw_heap = nil
	}
	if h.head_heap != nil {
		runtime.delete(h.head_heap, allocator)
		h.head_heap = nil
	}
}

proxy_connect_head_prepare :: proc(h: ^Proxy_Connect_Head, host: string, port: int, proxy: Proxy_Options, allocator: runtime.Allocator) -> Error {
	h.has_creds = len(proxy.username) > 0 || len(proxy.password) > 0
	auth_prefix := "Proxy-Authorization: Basic "
	if h.has_creds {
		if len(proxy.password) > max(int) - 1 - len(proxy.username) {
			return runtime.Allocator_Error.Out_Of_Memory
		}
		raw_len := len(proxy.username) + 1 + len(proxy.password)
		if raw_len <= len(h.raw_stack) {
			n := copy(h.raw_stack[:], transmute([]u8)proxy.username)
			h.raw_stack[n] = ':'
			n += 1
			n += copy(h.raw_stack[n:], transmute([]u8)proxy.password)
			h.raw = h.raw_stack[:n]
		} else {
			buf, aerr := make([]u8, raw_len, allocator)
			if aerr != nil {
				return aerr
			}
			h.raw_heap = buf
			n := copy(buf, transmute([]u8)proxy.username)
			buf[n] = ':'
			n += 1
			copy(buf[n:], transmute([]u8)proxy.password)
			h.raw = buf
		}
		h.encoded_len = base64.encoded_len(h.raw, {})
	}
	authority_len := authority_length(host, port)
	total_u64: u64 = 0
	if !proxy_len_add(&total_u64, len("CONNECT ")) || !proxy_len_add(&total_u64, authority_len) ||
	   !proxy_len_add(&total_u64, len(" HTTP/1.1\r\nHost: ")) || !proxy_len_add(&total_u64, authority_len) ||
	   !proxy_len_add(&total_u64, len("\r\n")) {
		return runtime.Allocator_Error.Out_Of_Memory
	}
	if h.has_creds {
		if !proxy_len_add(&total_u64, len(auth_prefix)) || !proxy_len_add(&total_u64, h.encoded_len) || !proxy_len_add(&total_u64, 2) {
			return runtime.Allocator_Error.Out_Of_Memory
		}
	}
	if !proxy_len_add(&total_u64, len("Proxy-Connection: Keep-Alive\r\n\r\n")) || total_u64 > u64(max(int)) {
		return runtime.Allocator_Error.Out_Of_Memory
	}
	total_len := int(total_u64)
	if total_len <= len(h.head_stack) {
		h.head = h.head_stack[:total_len]
	} else {
		buf, aerr := make([]u8, total_len, allocator)
		if aerr != nil {
			return aerr
		}
		h.head_heap = buf
		h.head = buf
	}
	return nil
}

proxy_connect_head_fill :: proc(h: ^Proxy_Connect_Head, host: string, port: int) -> bool {
	auth_prefix := "Proxy-Authorization: Basic "
	at := 0
	ok := proxy_buf_append_string(h.head, &at, "CONNECT ") && proxy_buf_append_authority(h.head, &at, host, port)
	ok = ok && proxy_buf_append_string(h.head, &at, " HTTP/1.1\r\nHost: ") && proxy_buf_append_authority(h.head, &at, host, port)
	ok = ok && proxy_buf_append_string(h.head, &at, "\r\n")
	if ok && h.has_creds {
		ok = proxy_buf_append_string(h.head, &at, auth_prefix)
		if ok {
			if _, berr := base64.encode_into_buf(h.head[at:at + h.encoded_len], h.raw, base64.ENC_TABLE, {}); berr != nil {
				return false
			}
			at += h.encoded_len
		}
		ok = ok && proxy_buf_append_string(h.head, &at, "\r\n")
	}
	ok = ok && proxy_buf_append_string(h.head, &at, "Proxy-Connection: Keep-Alive\r\n\r\n")
	return ok && at == len(h.head)
}

proxy_connect_send_head :: proc(sock: net.TCP_Socket, host: string, port: int, proxy: Proxy_Options, cancel: ^dial.Cancel_Token, allocator: runtime.Allocator) -> Error {
	h: Proxy_Connect_Head
	defer proxy_connect_head_free(&h, allocator)
	if perr := proxy_connect_head_prepare(&h, host, port, proxy, allocator); perr != nil {
		return perr
	}
	if !proxy_connect_head_fill(&h, host, port) {
		return Http_Error.Bad_State
	}
	return tcp_send_all(sock, h.head, cancel)
}

proxy_connect_read_reply :: proc(sock: net.TCP_Socket, cancel: ^dial.Cancel_Token) -> Error {
	buf: [MAX_PROXY_HEAD_BYTES]byte
	count := 0
	for {
		one: [1]byte
		if rerr := tcp_read_exact(sock, one[:], cancel); rerr != nil {
			return rerr
		}
		if count >= MAX_PROXY_HEAD_BYTES {
			return Http_Error.Proxy_Protocol
		}
		buf[count] = one[0]
		count += 1
		if !connect_head_prefix_valid(buf[:count]) {
			return Http_Error.Proxy_Protocol
		}
		if count >= 4 && buf[count - 4] == '\r' && buf[count - 3] == '\n' && buf[count - 2] == '\r' && buf[count - 1] == '\n' {
			break
		}
		if count >= 2 && buf[count - 2] == '\n' && buf[count - 1] == '\n' {
			break
		}
	}
	text := string(buf[:count])
	reply_headers: [32]Header
	reply_line: parse.Response_Line
	_, pst := parse.parse_response(transmute([]byte)text, &reply_line, reply_headers[:], 0, MAX_PROXY_HEAD_BYTES)
	if pst != .Complete {
		return Http_Error.Proxy_Protocol
	}
	if reply_line.status == 200 {
		return nil
	}
	if reply_line.status == 407 {
		return Http_Error.Proxy_Auth_Failed
	}
	return Http_Error.Proxy_Protocol
}

// proxy_connect_tunnel runs one HTTP CONNECT exchange over sock:
// the request, then a bounded response head read byte-wise (so no
// tunneled byte can be over-read past the head). 200 opens the
// tunnel, 407 is Proxy_Auth_Failed, anything else (garbage status
// line, oversized or truncated head) is Proxy_Protocol.
proxy_connect_tunnel :: proc(sock: net.TCP_Socket, host: string, port: int, proxy: Proxy_Options, cancel: ^dial.Cancel_Token, allocator := context.allocator) -> Error {
	if serr := proxy_connect_send_head(sock, host, port, proxy, cancel, allocator); serr != nil {
		return serr
	}
	return proxy_connect_read_reply(sock, cancel)
}

// proxy_socks5_tunnel runs the SOCKS5 greeting, optional RFC 1929
// auth and the CONNECT request with remote DNS: the target host
// goes out as a domain name (ATYP 3) unless it is an IP literal
// (ATYP 1/4). Every reply field is read exactly and checked;
// wrong version, a failure REP, an unknown ATYP or truncated
// bytes are Proxy_Protocol, auth refusals Proxy_Auth_Failed.
proxy_socks5_tunnel :: proc(sock: net.TCP_Socket, host: string, port: int, proxy: Proxy_Options, cancel: ^dial.Cancel_Token) -> Error {
	has_creds := len(proxy.username) > 0 || len(proxy.password) > 0
	greeting: [4]byte
	greeting[0] = 5
	ngreet := 3
	greeting[1] = 1
	if has_creds {
		greeting[1] = 2
		greeting[2] = 0
		greeting[3] = 2
		ngreet = 4
	} else {
		greeting[2] = 0
	}
	if serr := tcp_send_all(sock, greeting[:ngreet], cancel); serr != nil {
		return serr
	}
// Read byte-wise and classify each byte as it lands: a wrong
	// version byte is malformed the moment it arrives, so a
	// reset behind it cannot mask it as Connection_Closed.
	greet_ver: [1]byte
	if rerr := tcp_read_exact(sock, greet_ver[:], cancel); rerr != nil {
		return rerr
	}
	if greet_ver[0] != 5 {
		return Http_Error.Proxy_Protocol
	}
	greet_method: [1]byte
	if rerr := tcp_read_exact(sock, greet_method[:], cancel); rerr != nil {
		return rerr
	}
	switch greet_method[0] {
	case 0:
	case 2:
		if !has_creds {
			return Http_Error.Proxy_Auth_Failed
		}
		if aerr := socks5_authenticate(sock, proxy, cancel); aerr != nil {
			return aerr
		}
	case 0xff:
		return Http_Error.Proxy_Auth_Failed
	case:
		return Http_Error.Proxy_Protocol
	}
	if rerr := socks5_request(sock, host, port, cancel); rerr != nil {
		return rerr
	}
	return socks5_read_reply(sock, cancel)
}

// socks5_authenticate sends the RFC 1929 username/password block
// (lengths pre-validated to fit one byte) and checks the reply.
socks5_authenticate :: proc(sock: net.TCP_Socket, proxy: Proxy_Options, cancel: ^dial.Cancel_Token) -> Error {
	if len(proxy.username) > 255 || len(proxy.password) > 255 {
		return Http_Error.Bad_Url
	}
	msg: [1 + 1 + 255 + 1 + 255]byte
	n := 0
	msg[n] = 1
	n += 1
	msg[n] = u8(len(proxy.username))
	n += 1
	copy(msg[n:], transmute([]u8)proxy.username)
	n += len(proxy.username)
	msg[n] = u8(len(proxy.password))
	n += 1
	copy(msg[n:], transmute([]u8)proxy.password)
	n += len(proxy.password)
	if serr := tcp_send_all(sock, msg[:n], cancel); serr != nil {
		return serr
	}
aver: [1]byte
	if rerr := tcp_read_exact(sock, aver[:], cancel); rerr != nil {
		return rerr
	}
	if aver[0] != 1 {
		return Http_Error.Proxy_Protocol
	}
	astat: [1]byte
	if rerr := tcp_read_exact(sock, astat[:], cancel); rerr != nil {
		return rerr
	}
	if astat[0] != 0 {
		return Http_Error.Proxy_Auth_Failed
	}
	return nil
}

// socks5_request sends VER/CMD/RSV plus the target address (IP
// literal when host parses as one, domain otherwise for remote
// DNS) and port, big-endian.
socks5_request :: proc(sock: net.TCP_Socket, host: string, port: int, cancel: ^dial.Cancel_Token) -> Error {
	if port < 0 || port > 65535 {
		return Http_Error.Bad_Url
	}
	msg: [3 + 1 + 1 + 255 + 2]byte
	msg[0] = 5
	msg[1] = 1
	msg[2] = 0
	n := 3
	if ip4, ok := net.parse_ip4_address(host); ok {
		msg[n] = 1
		n += 1
		for b in ip4 {
			msg[n] = b
			n += 1
		}
	} else if ip6, ok6 := net.parse_ip6_address(host); ok6 {
		msg[n] = 4
		n += 1
		bytes6 := transmute([16]u8)ip6
		for b in bytes6 {
			msg[n] = b
			n += 1
		}
	} else {
		if len(host) == 0 || len(host) > 255 {
			return Http_Error.Bad_Url
		}
		msg[n] = 3
		n += 1
		msg[n] = u8(len(host))
		n += 1
		copy(msg[n:], transmute([]u8)host)
		n += len(host)
	}
	msg[n] = u8(port >> 8)
	n += 1
	msg[n] = u8(port)
	n += 1
	return tcp_send_all(sock, msg[:n], cancel)
}

// socks5_read_reply reads and validates the success reply header
// plus its bound address field, discarding the address. The header
// is read byte-wise: a wrong version or failure REP is malformed
// the moment that byte arrives, before any following transport
// error (reset, close) can mask it as Connection_Closed.
socks5_read_reply :: proc(sock: net.TCP_Socket, cancel: ^dial.Cancel_Token) -> Error {
	ver: [1]byte
	if rerr := tcp_read_exact(sock, ver[:], cancel); rerr != nil {
		return rerr
	}
	if ver[0] != 5 {
		return Http_Error.Proxy_Protocol
	}
	rep: [1]byte
	if rerr := tcp_read_exact(sock, rep[:], cancel); rerr != nil {
		return rerr
	}
	if rep[0] != 0 {
		return Http_Error.Proxy_Protocol
	}
	rsv: [1]byte
	if rerr := tcp_read_exact(sock, rsv[:], cancel); rerr != nil {
		return rerr
	}
	atyp: [1]byte
	if rerr := tcp_read_exact(sock, atyp[:], cancel); rerr != nil {
		return rerr
	}
	switch atyp[0] {
	case 1:
		rest: [6]byte
		return tcp_read_exact(sock, rest[:], cancel)
	case 4:
		rest: [18]byte
		return tcp_read_exact(sock, rest[:], cancel)
	case 3:
		len_byte: [1]byte
		if rerr := tcp_read_exact(sock, len_byte[:], cancel); rerr != nil {
			return rerr
		}
		rest: [257]byte
		return tcp_read_exact(sock, rest[:int(len_byte[0]) + 2], cancel)
	case:
		return Http_Error.Proxy_Protocol
	}
}
