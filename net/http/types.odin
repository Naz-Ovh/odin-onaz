package http

// A reusable HTTP/1.1 client package in two tiers: the high-level
// get/post/post_json/request helpers with redirects, decoding, a default
// User-Agent and bounded bodies, and the low-level Conn/dial/send/read_head/
// read_body building blocks they are made from. Proxies, cookies, Basic auth
// and the connection pool are opt-in through Options (or the low-level
// building blocks).

import "base:runtime"
import "core:crypto/cert_store"
import "core:crypto/tls"
import "core:io"
import "core:net"
import "core:strings"
import "core:time"
import "onaz:net/dial"
import "onaz:net/http/parse"
import "onaz:crypto/tls12"

// Method is an HTTP request method. Unknown methods are not representable;
// add one to this enum when a caller needs it.
Method :: enum {
	GET,
	HEAD,
	POST,
	PUT,
	PATCH,
	DELETE,
	QUERY,
	OPTIONS,
	TRACE,
	CONNECT,
}

method_string :: proc "contextless" (method: Method) -> string {
	switch method {
	case .GET:
		return "GET"
	case .HEAD:
		return "HEAD"
	case .POST:
		return "POST"
	case .PUT:
		return "PUT"
	case .PATCH:
		return "PATCH"
	case .DELETE:
		return "DELETE"
	case .QUERY:
		return "QUERY"
	case .OPTIONS:
		return "OPTIONS"
	case .TRACE:
		return "TRACE"
	case .CONNECT:
		return "CONNECT"
	}
	return "GET"
}

// Header is one HTTP field (the shared parser header type). Parsed values
// are trimmed of surrounding OWS; writers emit them verbatim.
Header :: parse.Header

// Byte_Range is an inclusive HTTP byte range: `Range: bytes=start-end`, or
// `bytes=start-` when end is nil.
Byte_Range :: struct {
	start: u64,
	end:   Maybe(u64),
}

// Request is one HTTP request. Headers are written in the given order after
// Host; Range, Connection and Content-Length lines are generated from the
// other fields and must not be supplied as headers. Userinfo in url is
// parsed out (see parse_url) and never written; build an Authorization
// header from it when needed.
Request :: struct {
	method:                 Method,
	url:                    string,
	headers:                []Header,
	range:                  Maybe(Byte_Range),
	body:                   []u8,
	decode_content_encoding: bool,
	max_decoded_bytes:      u64,
}

// Proxy_Kind selects how Dial_Options.proxy reaches the origin:
// None dials the origin directly (Happy Eyeballs), Http tunnels
// through an HTTP CONNECT proxy, Socks5 through a SOCKS5 proxy
// (RFC 1928/1929, remote DNS). Both tunnel kinds work for plain
// and TLS origins alike; the request itself is sent origin-form
// over the tunnel.
Proxy_Kind :: enum {
	None,
	Http,
	Socks5,
}

// Proxy_Options describes one proxy hop. host/port name the proxy
// (port 0 defaults to 80 for Http, 1080 for Socks5); username and
// password are borrowed for the dial and sent only to the proxy
// (Basic auth for CONNECT, RFC 1929 for SOCKS5). Credentials never
// appear in errors. The strings are not retained by the Conn.
Proxy_Options :: struct {
	kind:     Proxy_Kind,
	host:     string,
	port:     int,
	username: string,
	password: string,
}

// Dial_Options tunes one dial. A zero timeout uses the package default
// (CONNECT_TIMEOUT / READ_TIMEOUT / WRITE_TIMEOUT); a negative timeout
// disables that window (blocking io), as with net socket options.
// tls_root_store is the trusted-certificate store for this connection's
// handshake; nil uses the process default (OS roots, unless
// set_tls_root_store installed one). The store is borrowed for the
// dial only and is not retained by the Conn.
Dial_Options :: struct {
	connect_timeout: time.Duration,
	read_timeout:    time.Duration,
	write_timeout:   time.Duration,
	tls_root_store:  ^cert_store.Store,
	// tls12_session_cache, when non-nil, is the caller-owned TLS 1.2
	// session cache for the fallback handshake. Borrowed for the dial
	// only; nil disables resumption (or uses the Pool's own cache
	// when the pool dials).
	tls12_session_cache: ^tls12.Session_Cache,
	// proxy, when kind is not None, tunnels the connection (see
	// Proxy_Options). cancel, when non-nil, aborts the connect
	// phase promptly once triggered (see onaz:net/dial).
	proxy:           Proxy_Options,
	cancel:          ^dial.Cancel_Token,
}

// Content_Encoding names the single Content-Encoding token of a
// response, when one is present. Unsupported covers any token this
// package does not decode (including stacked encodings).
Content_Encoding :: enum {
	Identity,
	Gzip,
	Deflate,
	Unsupported,
}

// Content_Range is a parsed Content-Range header. start and end are nil for
// the unsatisfied form `bytes */total`; total is nil for `*`.
Content_Range :: struct {
	start: Maybe(u64),
	end:   Maybe(u64),
	total: Maybe(u64),
}

// Response is one parsed response head. read_head copies the reason and
// every header name/value plus the header array into one owned block
// (allocator); the slices point into that block and stay valid until
// free_response, independent of Conn reuse. A caller-built Response with
// owned_storage nil is not freed by free_response.
Response :: struct {
	status:           u16,
	reason:           string,
	headers:          []Header,
	content_length:   Maybe(u64),
	chunked:          bool,
	keep_alive:       bool,
	content_range:    Maybe(Content_Range),
	content_encoding: Content_Encoding,
	owned_storage:    []byte,
}

// free_response releases the one block read_head allocated for resp.
free_response :: proc(resp: Response, allocator := context.allocator) {
	if len(resp.owned_storage) > 0 {
		runtime.delete(resp.owned_storage, allocator)
	}
}

// header_value returns the first value for name (case-insensitive), or nil.
header_value :: proc(resp: Response, name: string) -> Maybe(string) {
	if value, ok := parse.header_get(resp.headers, name); ok {
		return value
	}
	return nil
}

// header returns the first value for name, or "" when absent.
header :: proc(resp: Response, name: string) -> string {
	value := header_value(resp, name)
	if value == nil {
		return ""
	}
	return value.(string)
}

// Http_Error describes failures detected by this package itself. Transport
// and allocator failures arrive as their own union members in Error.
Http_Error :: enum {
	None,
	Bad_Url,
	Unsupported_Scheme,
	Bad_Status_Line,
	Bad_Header,
	Head_Too_Large,
	Too_Many_Headers,
	Bad_Content_Length,
	Bad_Content_Range,
	Bad_Chunk_Size,
	Unexpected_Eof,
	Closed,
	Bad_State,
	Timed_Out,
	Unsupported_Content_Encoding,
	Bad_Content_Encoding,
	Decoded_Body_Too_Large,
	Body_Too_Large,
	Bad_Status,
	Too_Many_Redirects,
	Redirect_Downgrade,
	Cancelled,
	Proxy_Auth_Failed,
	Proxy_Protocol,
	Bad_Cookie,
}

// Error is the package error union: its own errors, net errors, tls errors
// (a TLS 1.2-only server fails here during the handshake), io errors
// (including io.Error.EOF from body_read and body readers) and allocation
// failures.
Error :: union #shared_nil {
	Http_Error,
	net.Network_Error,
	tls.Error,
	io.Error,
	runtime.Allocator_Error,
}

lower_byte :: proc "contextless" (c: byte) -> byte {
	if c >= 'A' && c <= 'Z' {
		return c + ('a' - 'A')
	}
	return c
}

eq_ignore_case :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if lower_byte(a[i]) != lower_byte(b[i]) {
			return false
		}
	}
	return true
}

has_prefix_ignore_case :: proc "contextless" (s, prefix: string) -> bool {
	if len(s) < len(prefix) {
		return false
	}
	return eq_ignore_case(s[:len(prefix)], prefix)
}

// trim_ows trims HTTP optional whitespace (space and tab) from both ends.
trim_ows :: proc "contextless" (s: string) -> string {
	start := 0
	end := len(s)
	for start < end && (s[start] == ' ' || s[start] == '\t') {
		start += 1
	}
	for end > start && (s[end - 1] == ' ' || s[end - 1] == '\t') {
		end -= 1
	}
	return s[start:end]
}

// parse_u64_decimal parses a strict unsigned decimal: digits only, no sign,
// no spaces. It reports false on any malformed digit or overflow.
parse_u64_decimal :: proc "contextless" (s: string) -> (value: u64, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		digit := u64(c - '0')
		if value > (max(u64) - digit) / 10 {
			return 0, false
		}
		value = value * 10 + digit
	}
	return value, true
}

// parse_u64_hex parses a strict unsigned hexadecimal (chunk sizes).
parse_u64_hex :: proc "contextless" (s: string) -> (value: u64, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	for i in 0 ..< len(s) {
		c := s[i]
		digit: u64
		switch {
		case c >= '0' && c <= '9':
			digit = u64(c - '0')
		case c >= 'a' && c <= 'f':
			digit = u64(c - 'a' + 10)
		case c >= 'A' && c <= 'F':
			digit = u64(c - 'A' + 10)
		case:
			return 0, false
		}
		if value > (max(u64) - digit) / 16 {
			return 0, false
		}
		value = value * 16 + digit
	}
	return value, true
}

write_u64_to_builder :: proc(b: ^strings.Builder, value: u64) {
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
	for i := n - 1; i >= 0; i -= 1 {
		strings.write_byte(b, digits[i])
	}
}
