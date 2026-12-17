package http

import "base:runtime"
import "core:crypto/tls"
import "core:net"
import "core:time"
import "onaz:net/dial"
import "onaz:crypto/tls12"

RECV_BUFFER_SIZE :: 8192
MAX_CHUNK_LINE_BYTES :: 8192

// Socket timeouts, matching the Rust engine: a connect attempt and a
// silent read each get the same 30 s window (IDM reports both at 0x1e
// seconds). dial applies all three; callers may retune a live Conn
// with set_timeouts / set_read_timeout.
CONNECT_TIMEOUT :: 30 * time.Second
READ_TIMEOUT :: 30 * time.Second
WRITE_TIMEOUT :: 30 * time.Second

Framing_Kind :: enum {
	None,
	Length,
	Chunked,
	Until_Close,
}

Chunk_State :: enum {
	Size,
	Data,
	After_Data,
	Trailers,
	Done,
}

// Conn is one TCP or TLS connection reusable for keep-alive requests.
// The zero value is a valid closed connection. After a successful dial a
// Conn must never be copied: it owns a tls.Socket or tls12.Socket.
Conn :: struct {
	tcp:          net.TCP_Socket,
	sock:         union {
		tls.Socket,
		tls12.Socket,
	},
	is_tls:       bool,
	open:         bool,
	broken:       bool,
	eof:          bool,
	origin:       string,
	allocator:    runtime.Allocator,
	rbuf:         [RECV_BUFFER_SIZE]byte,
	rpos:         int,
	rend:         int,
	last_method:  Method,
	framing:      Framing_Kind,
	remaining:    u64,
	chunk_left:   u64,
	chunk_state:  Chunk_State,
	body_done:    bool,
	reusable:     bool,
	want_decode:  bool,
	max_decoded:  u64,
	decode_kind:  Content_Encoding,
	decode_done:  bool,
	decoder:      ^Decode_State,
	// pool_identity is owned (conn.allocator) and set by the
	// connection pool at checkout; empty for direct dials.
	pool_identity: string,
	// received_input is reset by send and set once any response byte
	// arrives, so a reused pooled connection that failed before a
	// response byte can be retried safely on a fresh connection.
	received_input: bool,
}

wrap_net_error :: proc "contextless" (err: net.Network_Error) -> Error {
	return err
}

wrap_tls_error :: proc "contextless" (err: tls.Error) -> Error {
	return err
}

// A blocking socket with SO_RCVTIMEO/SO_SNDTIMEO reports an expired
// window as Timeout (ETIMEDOUT) or Would_Block (EAGAIN), by platform;
// both mean Timed_Out here.
recv_timeout_err :: proc "contextless" (terr: tls.Error) -> bool {
	#partial switch e in terr {
	case net.TCP_Recv_Error:
		return e == .Timeout || e == .Would_Block
	case net.TCP_Send_Error:
		return e == .Timeout || e == .Would_Block
	case:
		return false
	}
}

apply_socket_timeouts :: proc(tcp: net.TCP_Socket, read_timeout: time.Duration, write_timeout: time.Duration) -> Error {
	if rerr := net.set_option(tcp, .Receive_Timeout, read_timeout); rerr != nil {
		return wrap_net_error(net.Network_Error(rerr))
	}
	if werr := net.set_option(tcp, .Send_Timeout, write_timeout); werr != nil {
		return wrap_net_error(net.Network_Error(werr))
	}
	return nil
}

// set_timeouts retunes a dialed connection's read and send windows.
// A zero or negative window disables that timeout (blocking io).
set_timeouts :: proc(conn: ^Conn, read_timeout: time.Duration, write_timeout: time.Duration) -> Error {
	if conn == nil || !conn.open {
		return Http_Error.Bad_State
	}
	return apply_socket_timeouts(conn.tcp, read_timeout, write_timeout)
}

// set_read_timeout retunes only the read window of a dialed connection.
set_read_timeout :: proc(conn: ^Conn, timeout: time.Duration) -> Error {
	if conn == nil || !conn.open {
		return Http_Error.Bad_State
	}
	if rerr := net.set_option(conn.tcp, .Receive_Timeout, timeout); rerr != nil {
		return wrap_net_error(net.Network_Error(rerr))
	}
	return nil
}

map_dial_error :: proc "contextless" (derr: dial.Dial_Error) -> Error {
	switch derr {
	case .Timed_Out:
		return Http_Error.Timed_Out
	case .Refused:
		return wrap_net_error(net.Network_Error(net.Dial_Error.Refused))
	case .Unreachable:
		return wrap_net_error(net.Network_Error(net.Dial_Error.Host_Unreachable))
	case .Cancelled:
		return Http_Error.Cancelled
	case .Resolve_Failed:
		return wrap_net_error(net.Network_Error(net.Resolve_Error.Unable_To_Resolve))
	case .Invalid:
		return Http_Error.Bad_Url
	case .Io, .None:
		return wrap_net_error(net.Network_Error(net.Dial_Error.Unknown))
	}
	return wrap_net_error(net.Network_Error(net.Dial_Error.Unknown))
}

// dial opens a connection to url's origin (http on 80, https on 443 unless
// the URL names a port) with CONNECT_TIMEOUT, and gives the socket
// READ_TIMEOUT / WRITE_TIMEOUT windows. HTTPS uses TLS 1.3 with the
// operating system's root certificates, falling back to TLS 1.2
// (onaz:crypto/tls12) on a version refusal only; see tls_fallback.odin. On
// failure conn is left closed.
@(require_results)
dial :: proc(conn: ^Conn, url: string, allocator := context.allocator) -> Error {
	return dial_with_options(conn, url, {}, allocator)
}

// dial_with_timeout is dial with an explicit connect-attempt window;
// expiry returns Http_Error.Timed_Out. Read and write windows stay
// READ_TIMEOUT / WRITE_TIMEOUT.
@(require_results)
dial_with_timeout :: proc(conn: ^Conn, url: string, timeout: time.Duration, allocator := context.allocator) -> Error {
	return dial_with_options(conn, url, Dial_Options{connect_timeout = timeout}, allocator)
}

// dial_with_options is dial with per-connection timeouts, trust roots,
// proxy tunnelling and cancellation. Zero timeout fields use CONNECT_TIMEOUT / READ_TIMEOUT /
// WRITE_TIMEOUT. Read and write windows are applied to the TCP
// socket before any TLS handshake and carried onto the TLS 1.2
// fallback's fresh socket, so they hold on plain, TLS 1.3 and
// TLS 1.2 connections alike. The connect itself is Happy
// Eyeballs (see onaz:net/dial) directly or to the proxy host,
// and options.cancel aborts that phase promptly.
@(require_results)
dial_with_options :: proc(conn: ^Conn, url: string, options: Dial_Options, allocator := context.allocator) -> Error {
	connect_timeout := options.connect_timeout
	if connect_timeout == 0 {
		connect_timeout = CONNECT_TIMEOUT
	}
	read_timeout := options.read_timeout
	if read_timeout == 0 {
		read_timeout = READ_TIMEOUT
	}
	write_timeout := options.write_timeout
	if write_timeout == 0 {
		write_timeout = WRITE_TIMEOUT
	}
	if conn == nil {
		return Http_Error.Bad_State
	}
	if conn.open {
		return Http_Error.Bad_State
	}
	parsed, perr := parse_url(url)
	if perr != nil {
		return perr
	}
	port := int(parsed.port)
	tcp, terr := open_transport(parsed.host, port, connect_timeout, read_timeout, write_timeout, options, allocator)
	if terr != nil {
		return terr
	}
	origin, oerr := origin_of(parsed, allocator)
	if oerr != nil {
		net.close(tcp)
		return oerr
	}
	conn^ = Conn{}
	conn.tcp = tcp
	conn.origin = origin
	conn.allocator = allocator
	conn.open = true
	conn.body_done = true
	conn.last_method = .GET
	if eq_ignore_case(parsed.scheme, "https") {
		if herr := dial_tls(conn, tcp, parsed.host, port, connect_timeout, read_timeout, write_timeout, options, allocator); herr != nil {
			return dial_fail(conn, conn.tcp, origin, allocator, herr)
		}
		conn.is_tls = true
	}
	return nil
}

// dial_tls runs the HTTPS handshake for a fresh connection: TLS 1.3
// first, unless this host is remembered as TLS 1.2-only, in which
// case TLS 1.2 goes first. A version refusal from TLS 1.3 retries
// once on a fresh transport connection (reopening any proxy
// tunnel) with TLS 1.2 and remembers
// the host; any other TLS 1.3 failure (including certificate
// failures) is returned without retrying. On failure tcp ownership
// stays with the caller (see dial_fail); on the fallback path the
// first tcp is closed here and replaced by a new one in conn.tcp,
// which the caller then owns for dial_fail.
dial_tls :: proc(
	conn: ^Conn,
	tcp: net.TCP_Socket,
	host: string,
	port: int,
	timeout: time.Duration,
	read_timeout: time.Duration,
	write_timeout: time.Duration,
	options: Dial_Options,
	allocator: runtime.Allocator,
) -> Error {
	if host_needs_tls12(host, port) {
		return handshake12_into_conn(conn, tcp, host, port, options.tls_root_store, options.tls12_session_cache, allocator)
	}
	herr := handshake13_into_conn(conn, tcp, host, options.tls_root_store, allocator)
	if herr == nil {
		return nil
	}
	if !tls13_is_version_refusal(herr) {
		return herr
	}
	net.close(tcp)
	conn.sock = nil
	tcp2, terr := open_transport(host, port, timeout, read_timeout, write_timeout, options, allocator)
	if terr != nil {
		conn.tcp = {}
		return terr
	}
	conn.tcp = tcp2
	if herr12 := handshake12_into_conn(conn, tcp2, host, port, options.tls_root_store, options.tls12_session_cache, allocator); herr12 != nil {
		return herr12
	}
	remember_tls12_host(host, port)
	return nil
}

// reusable reports whether conn can carry another request to the same
// origin: open, unbroken, keep-alive allowed by the last response, and
// its body fully drained.
reusable :: proc(conn: ^Conn) -> bool {
	if conn == nil {
		return false
	}
	return conn.open && !conn.broken && conn.reusable && conn.body_done
}

// close releases the connection and resets it to the zero (closed) state.
close :: proc(conn: ^Conn) {
	if conn == nil {
		return
	}
	destroy_decode_state(conn)
	switch &s in conn.sock {
	case tls.Socket:
		tls.close(&s)
	case tls12.Socket:
		tls12.close(&s)
	case nil:
		if conn.open {
			net.close(conn.tcp)
		}
	}
	if len(conn.origin) > 0 {
		runtime.delete(conn.origin, conn.allocator)
	}
	if len(conn.pool_identity) > 0 {
		runtime.delete(conn.pool_identity, conn.allocator)
	}
	conn^ = Conn{}
}

// recv_tls12_into mirrors the TLS 1.3 recv errors-into-eof mapping
// for a tls12 socket: close_notify becomes eof, socket-window
// expiry becomes Http_Error.Timed_Out, everything else wraps via
// wrap_tls12_error.
recv_tls12_into :: proc(conn: ^Conn, sock: ^tls12.Socket, dst: []byte) -> (n: int, eof: bool, err: Error) {
	count, terr := tls12.recv(sock, dst)
	if count > 0 {
		conn.received_input = true
	}
	if terr != nil {
		if terr == tls12.Protocol_Error.Close_Notify {
			conn.eof = true
			if count > 0 {
				return count, false, nil
			}
			return 0, true, nil
		}
		conn.broken = true
		conn.reusable = false
		if tls12_error_is_timeout(terr) {
			return count, false, Http_Error.Timed_Out
		}
		return count, false, wrap_tls12_error(terr)
	}
	if count == 0 {
		conn.eof = true
		return 0, true, nil
	}
	return count, false, nil
}

recv_into :: proc(conn: ^Conn, dst: []byte) -> (n: int, eof: bool, err: Error) {
	if conn.eof {
		return 0, true, nil
	}
	switch &s in conn.sock {
	case tls12.Socket:
		return recv_tls12_into(conn, &s, dst)
	case tls.Socket:
		count, terr := tls.recv(&s, dst)
		if count > 0 {
			conn.received_input = true
		}
		if terr != nil {
			if terr == tls.Protocol_Error.Close_Notify {
				conn.eof = true
				if count > 0 {
					return count, false, nil
				}
				return 0, true, nil
			}
			conn.broken = true
			conn.reusable = false
			if recv_timeout_err(terr) {
				return count, false, Http_Error.Timed_Out
			}
			return count, false, wrap_tls_error(terr)
		}
		if count == 0 {
			conn.eof = true
			return 0, true, nil
		}
		return count, false, nil
	case nil:
	}
	count, nerr := net.recv_tcp(conn.tcp, dst)
	if count > 0 {
		conn.received_input = true
	}
	if nerr != nil {
		conn.broken = true
		conn.reusable = false
		if nerr == .Timeout || nerr == .Would_Block {
			return 0, false, Http_Error.Timed_Out
		}
		return 0, false, wrap_net_error(net.Network_Error(nerr))
	}
	if count == 0 {
		conn.eof = true
		return 0, true, nil
	}
	return count, false, nil
}

fill_buffer :: proc(conn: ^Conn) -> (avail: int, eof: bool, err: Error) {
	if conn.rpos < conn.rend {
		return conn.rend - conn.rpos, false, nil
	}
	conn.rpos = 0
	conn.rend = 0
	n, is_eof, rerr := recv_into(conn, conn.rbuf[:])
	if rerr != nil {
		return 0, false, rerr
	}
	if is_eof {
		return 0, true, nil
	}
	conn.rend = n
	return n, false, nil
}

read_byte :: proc(conn: ^Conn) -> (b: byte, eof: bool, err: Error) {
	avail, is_eof, ferr := fill_buffer(conn)
	_ = avail
	if ferr != nil {
		return 0, false, ferr
	}
	if is_eof {
		return 0, true, nil
	}
	b = conn.rbuf[conn.rpos]
	conn.rpos += 1
	return b, false, nil
}

read_some :: proc(conn: ^Conn, dst: []byte) -> (n: int, eof: bool, err: Error) {
	if conn.rpos < conn.rend {
		count := min(len(dst), conn.rend - conn.rpos)
		copy(dst, conn.rbuf[conn.rpos:conn.rend][:count])
		conn.rpos += count
		return count, false, nil
	}
	return recv_into(conn, dst)
}

write_all :: proc(conn: ^Conn, data: []byte) -> Error {
	sent := 0
	for sent < len(data) {
		n := 0
		switch &s in conn.sock {
		case tls12.Socket:
			count, terr := tls12.send(&s, data[sent:])
			if terr != nil {
				conn.broken = true
				conn.reusable = false
				if tls12_error_is_timeout(terr) {
					return Http_Error.Timed_Out
				}
				return wrap_tls12_error(terr)
			}
			n = count
		case tls.Socket:
			count, terr := tls.send(&s, data[sent:])
			if terr != nil {
				conn.broken = true
				conn.reusable = false
				if recv_timeout_err(terr) {
					return Http_Error.Timed_Out
				}
				return wrap_tls_error(terr)
			}
			n = count
		case nil:
			count, serr := net.send_tcp(conn.tcp, data[sent:])
			if serr != nil {
				conn.broken = true
				conn.reusable = false
				if serr == .Timeout || serr == .Would_Block {
					return Http_Error.Timed_Out
				}
				return wrap_net_error(net.Network_Error(serr))
			}
			n = count
		}
		if n <= 0 {
			conn.broken = true
			conn.reusable = false
			return Http_Error.Bad_State
		}
		sent += n
	}
	return nil
}

hex_digit_value :: proc "contextless" (c: byte) -> (digit: u64, ok: bool) {
	switch {
	case c >= '0' && c <= '9':
		return u64(c - '0'), true
	case c >= 'a' && c <= 'f':
		return u64(c - 'a' + 10), true
	case c >= 'A' && c <= 'F':
		return u64(c - 'A' + 10), true
	case:
		return 0, false
	}
}

read_chunk_size :: proc(conn: ^Conn) -> (size: u64, err: Error) {
	digits := 0
	extensions := false
	line_bytes := 0
	for {
		b, eof, rerr := read_byte(conn)
		if rerr != nil {
			return 0, rerr
		}
		if eof {
			return 0, Http_Error.Unexpected_Eof
		}
		line_bytes += 1
		if line_bytes > MAX_CHUNK_LINE_BYTES {
			return 0, Http_Error.Bad_Chunk_Size
		}
		if b == '\n' {
			if digits == 0 {
				if line_bytes <= 2 {
					line_bytes = 0
					continue
				}
				return 0, Http_Error.Bad_Chunk_Size
			}
			return size, nil
		}
		if extensions || b == '\r' {
			continue
		}
		if b == ';' {
			extensions = true
			continue
		}
		digit, ok := hex_digit_value(b)
		if !ok {
			return 0, Http_Error.Bad_Chunk_Size
		}
		if size > (max(u64) - digit) / 16 {
			return 0, Http_Error.Bad_Chunk_Size
		}
		size = size * 16 + digit
		digits += 1
	}
}

consume_chunk_crlf :: proc(conn: ^Conn) -> Error {
	b, eof, err := read_byte(conn)
	if err != nil {
		return err
	}
	if eof {
		return Http_Error.Unexpected_Eof
	}
	if b == '\n' {
		return nil
	}
	if b != '\r' {
		return Http_Error.Bad_Chunk_Size
	}
	b2, eof2, err2 := read_byte(conn)
	if err2 != nil {
		return err2
	}
	if eof2 {
		return Http_Error.Unexpected_Eof
	}
	if b2 != '\n' {
		return Http_Error.Bad_Chunk_Size
	}
	return nil
}

consume_trailers :: proc(conn: ^Conn) -> Error {
	lines := 0
	for {
		line_len := 0
		first: byte = 0
		for {
			b, eof, err := read_byte(conn)
			if err != nil {
				return err
			}
			if eof {
				return Http_Error.Unexpected_Eof
			}
			if b == '\n' {
				break
			}
			if line_len == 0 {
				first = b
			}
			line_len += 1
			if line_len > MAX_CHUNK_LINE_BYTES {
				return Http_Error.Bad_Chunk_Size
			}
		}
		if line_len == 0 || (line_len == 1 && first == '\r') {
			return nil
		}
		lines += 1
		if lines > MAX_HEADERS {
			return Http_Error.Bad_Chunk_Size
		}
	}
}

read_body_chunked :: proc(conn: ^Conn, buf: []u8) -> (n: int, done: bool, err: Error) {
	for {
		switch conn.chunk_state {
		case .Size:
			size, serr := read_chunk_size(conn)
			if serr != nil {
				return 0, false, serr
			}
			if size == 0 {
				conn.chunk_state = .Trailers
				continue
			}
			conn.chunk_left = size
			conn.chunk_state = .Data
			continue
		case .Data:
			if conn.chunk_left == 0 {
				conn.chunk_state = .After_Data
				continue
			}
			want := min(u64(len(buf)), conn.chunk_left)
			count, eof, rerr := read_some(conn, buf[:int(want)])
			if rerr != nil {
				return 0, false, rerr
			}
			if count == 0 || eof {
				return 0, false, Http_Error.Unexpected_Eof
			}
			conn.chunk_left -= u64(count)
			if conn.chunk_left == 0 {
				conn.chunk_state = .After_Data
			}
			return count, false, nil
		case .After_Data:
			cerr := consume_chunk_crlf(conn)
			if cerr != nil {
				return 0, false, cerr
			}
			conn.chunk_state = .Size
			continue
		case .Trailers:
			terr := consume_trailers(conn)
			if terr != nil {
				return 0, false, terr
			}
			conn.chunk_state = .Done
			conn.body_done = true
			return 0, true, nil
		case .Done:
			conn.body_done = true
			return 0, true, nil
		}
	}
}

// read_body streams body bytes into buf (never buffering a whole body).
// n is the byte count, done is true when the body is complete (including
// immediately for HEAD and 204/304 responses). After an error the
// connection is unusable and should be closed. When the request opted
// into decoding (Request.decode_content_encoding) and the response
// carries a gzip or deflate Content-Encoding, the bytes delivered are
// the decoded ones; see decode.odin.
@(require_results)
read_body :: proc(conn: ^Conn, buf: []u8) -> (n: int, done: bool, err: Error) {
	if conn != nil && conn.open && !conn.broken && conn.want_decode && conn.decode_kind != .Identity {
		return read_body_decoded(conn, buf)
	}
	return read_body_raw(conn, buf)
}

// read_body_raw is read_body without Content-Encoding decoding: the
// framed bytes exactly as they arrive.
@(require_results)
read_body_raw :: proc(conn: ^Conn, buf: []u8) -> (n: int, done: bool, err: Error) {
	if conn == nil || !conn.open || conn.broken {
		return 0, false, Http_Error.Closed
	}
	defer if err != nil {
		conn.reusable = false
		conn.broken = true
	}
	if conn.framing == .None {
		return 0, false, Http_Error.Bad_State
	}
	if conn.body_done {
		return 0, true, nil
	}
	if len(buf) == 0 {
		return 0, false, nil
	}
	switch conn.framing {
	case .None:
		return 0, false, Http_Error.Bad_State
	case .Length:
		if conn.remaining == 0 {
			conn.body_done = true
			return 0, true, nil
		}
		want := min(u64(len(buf)), conn.remaining)
		count, eof, rerr := read_some(conn, buf[:int(want)])
		if rerr != nil {
			return 0, false, rerr
		}
		if count == 0 || eof {
			return 0, false, Http_Error.Unexpected_Eof
		}
		conn.remaining -= u64(count)
		if conn.remaining == 0 {
			conn.body_done = true
		}
		return count, conn.body_done, nil
	case .Until_Close:
		count, _, rerr := read_some(conn, buf)
		if rerr != nil {
			return 0, false, rerr
		}
		if count == 0 {
			conn.body_done = true
			return 0, true, nil
		}
		return count, false, nil
	case .Chunked:
		return read_body_chunked(conn, buf)
	}
	return 0, false, Http_Error.Bad_State
}
