package ono

import "core:net"
import "core:strconv"
import "core:mem"
import server "onaz:net/http/server"

// DEFAULT_PROXY_HEADER is the header that names the client when App_Options.proxy_header is empty.
DEFAULT_PROXY_HEADER :: "X-Forwarded-For"

// Trusted_Range is one trusted proxy address or network. The bytes are in network order; an IPv4
// range uses the first 4 bytes.
@(private)
Trusted_Range :: struct {
	bytes: [16]u8,
	bits:  u8,
	v6:    bool,
}

// Request_Env is what a request needs to know about its app that does not depend on the state type.
// app_compile builds it once; a request holds a pointer to it.
Request_Env :: struct {
	trusted:      []Trusted_Range,
	unix_trusted: bool, // A Unix socket peer is a trusted proxy.
	proxy_header: string,
}

// ip_parse reads one IP address and nothing else: a port, brackets or spaces make it fail. An IPv4-mapped
// IPv6 address (::ffff:1.2.3.4) becomes an IPv4 address.
@(private)
ip_parse :: proc(text: string) -> (addr: net.Address, ok: bool) {
	if len(text) == 0 {
		return nil, false
	}
	colons := 0
	for ch in transmute([]u8)text {
		switch ch {
		case '[', ']', ' ', '\t', '%', '/':
			return nil, false
		case ':':
			colons += 1
		}
	}
	switch colons {
	case 0:
		a4, ok4 := net.parse_ip4_address(text)
		if !ok4 {
			return nil, false
		}
		return a4, true
	case 1:
		return nil, false // IPv4 with a port.
	}
	a6, ok6 := net.parse_ip6_address(text)
	if !ok6 {
		return nil, false
	}
	return ip_fold(net.Address(a6)), true
}

// ip_fold turns an IPv4-mapped IPv6 address into an IPv4 address and leaves every other address as it is.
@(private)
ip_fold :: proc(addr: net.Address) -> net.Address {
	a6, is6 := addr.(net.IP6_Address)
	if !is6 {
		return addr
	}
	if a6[0] == 0 && a6[1] == 0 && a6[2] == 0 && a6[3] == 0 && a6[4] == 0 && a6[5] == 0xffff {
		hi, lo := u16(a6[6]), u16(a6[7])
		return net.IP4_Address{u8(hi >> 8), u8(hi), u8(lo >> 8), u8(lo)}
	}
	return addr
}

// ip_bytes writes an address in network order and tells if it is IPv6.
@(private)
ip_bytes :: proc(addr: net.Address) -> (bytes: [16]u8, v6: bool) {
	switch a in addr {
	case net.IP4_Address:
		bytes[0], bytes[1], bytes[2], bytes[3] = a[0], a[1], a[2], a[3]
		return bytes, false
	case net.IP6_Address:
		for word, i in a {
			bytes[2 * i] = u8(u16(word) >> 8)
			bytes[2 * i + 1] = u8(u16(word))
		}
		return bytes, true
	}
	return bytes, false
}

// trusted_parse reads one entry of App_Options.trusted_proxies: `unix`, an address or a network.
@(private)
trusted_parse :: proc(text: string) -> (r: Trusted_Range, unix: bool, ok: bool) {
	if text == "unix" {
		return {}, true, true
	}
	addr_text := text
	prefix := -1
	for i in 0 ..< len(text) {
		if text[i] == '/' {
			value, pok := strconv.parse_int(text[i + 1:], 10)
			if !pok || value < 0 || len(text[i + 1:]) > 3 {
				return {}, false, false
			}
			addr_text, prefix = text[:i], value
			break
		}
	}
	// A network written as mapped IPv6 (::ffff:10.0.0.0/104) is the IPv4 network.
	folded := false
	if prefix >= 0 {
		if raw, v6 := ip_parse_unfolded(addr_text); v6 {
			folded = ip_is_mapped(raw)
		}
	}
	addr, aok := ip_parse(addr_text)
	if !aok {
		return {}, false, false
	}
	r.bytes, r.v6 = ip_bytes(addr)
	max_bits := 128 if r.v6 else 32
	if folded {
		prefix -= 96
	}
	if prefix < 0 {
		if folded {
			return {}, false, false
		}
		prefix = max_bits
	}
	if prefix > max_bits {
		return {}, false, false
	}
	r.bits = u8(prefix)
	return r, false, true
}

// ip_parse_unfolded parses an IPv6 text without folding, to see how a network was written.
@(private)
ip_parse_unfolded :: proc(text: string) -> (addr: net.Address, v6: bool) {
	a6, ok := net.parse_ip6_address(text)
	if !ok {
		return nil, false
	}
	return net.Address(a6), true
}

@(private)
ip_is_mapped :: proc(addr: net.Address) -> bool {
	_, is4 := ip_fold(addr).(net.IP4_Address)
	return is4
}

// range_has tells if the address is inside the network of r. An address of the other family never is.
@(private)
range_has :: proc(r: Trusted_Range, addr: net.Address) -> bool {
	bytes, v6 := ip_bytes(addr)
	if v6 != r.v6 {
		return false
	}
	bits := int(r.bits)
	whole := bits / 8
	for i in 0 ..< whole {
		if bytes[i] != r.bytes[i] {
			return false
		}
	}
	if rest := bits % 8; rest != 0 {
		mask := u8(0xff) << u8(8 - rest)
		return bytes[whole] & mask == r.bytes[whole] & mask
	}
	return true
}

// env_prepare reads trusted_proxies and proxy_header of the options once, into allocator.
// It returns an empty string when all is well, and otherwise the first problem in plain words.
@(private)
env_prepare :: proc(options: App_Options, allocator: mem.Allocator) -> (env: Request_Env, problem: string) {
	env.proxy_header = options.proxy_header if len(options.proxy_header) > 0 else DEFAULT_PROXY_HEADER
	for ch in transmute([]u8)env.proxy_header {
		if !header_token_char(ch) {
			return {}, "the proxy header is not a header name"
		}
	}
	if len(options.trusted_proxies) == 0 {
		return env, ""
	}
	list, err := make([]Trusted_Range, len(options.trusted_proxies), allocator)
	if err != nil {
		return {}, "out of memory"
	}
	count := 0
	for text in options.trusted_proxies {
		r, unix, ok := trusted_parse(text)
		if !ok {
			return {}, "this is not an address, a network or `unix`"
		}
		if unix {
			env.unix_trusted = true
			continue
		}
		list[count] = r
		count += 1
	}
	env.trusted = list[:count]
	return env, ""
}

// header_token_char tells if a byte may be in a header name.
@(private)
header_token_char :: proc "contextless" (ch: u8) -> bool {
	switch ch {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9':
		return true
	case '!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^', '_', '`', '|', '~':
		return true
	}
	return false
}

// is_trusted tells if a peer address is a trusted proxy.
@(private)
is_trusted :: proc(env: ^Request_Env, addr: net.Address) -> bool {
	for r in env.trusted {
		if range_has(r, addr) {
			return true
		}
	}
	return false
}

// client_address returns the address of the client. It is the address of the peer, unless the peer is a
// trusted proxy: then it is the last address of the proxy header (X-Forwarded-For by default) that is not
// a trusted proxy itself, read from the right. It returns false when the peer address is not known.
// An IPv4-mapped IPv6 address counts as IPv4. A request that never asks for it pays nothing.
client_address :: proc(r: ^Request) -> (net.Address, bool) {
	if r == nil || r.raw_server == nil || r._env == nil {
		return nil, false
	}
	peer, unix, err := server.response_peer_address(r.raw_resp)
	if err != .None {
		return nil, false
	}
	env := r._env
	trusted := env.unix_trusted if unix else is_trusted(env, peer)
	if !trusted {
		return peer, !unix
	}
	current, have := peer, !unix
	// Header lines are walked from the last one; inside a line, entries from the right.
	for i := len(r.req_headers) - 1; i >= 0; i -= 1 {
		h := r.req_headers[i]
		if !eq_ci_ascii(h.name, env.proxy_header) {
			continue
		}
		value := h.value
		for len(value) > 0 {
			cut := len(value)
			for cut > 0 && value[cut - 1] != ',' {
				cut -= 1
			}
			entry := trim_ows(value[cut:])
			addr, ok := ip_parse(entry)
			if !ok {
				return current, have
			}
			current, have = addr, true
			if !is_trusted(env, addr) {
				return current, true
			}
			value = value[:max(cut - 1, 0)]
		}
	}
	return current, have
}
