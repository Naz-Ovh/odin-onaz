package request

import "core:net"
import "core:strconv"
import server "onaz:net/http/server"

// Internal: parses an IPv4 or IPv6 literal (no port, no brackets). Mapped IPv6 folds to IPv4.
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

// Internal: folds an IPv4-mapped IPv6 address to IPv4. Other addresses pass through.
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

// Internal: the address bytes of addr, and whether it is IPv6.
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

// Internal: parses "unix", an address, or a network such as 10.0.0.0/8 into a Trusted_Range.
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

// Internal: parses an IPv6 literal without folding a mapped IPv4 form.
ip_parse_unfolded :: proc(text: string) -> (addr: net.Address, v6: bool) {
	a6, ok := net.parse_ip6_address(text)
	if !ok {
		return nil, false
	}
	return net.Address(a6), true
}

// Internal: tells whether addr is an IPv4-mapped IPv6 address.
ip_is_mapped :: proc(addr: net.Address) -> bool {
	_, is4 := ip_fold(addr).(net.IP4_Address)
	return is4
}

// Internal: tells whether addr lies in the network r. Families must match.
range_has :: proc(r: Trusted_Range, addr: net.Address) -> bool {
	bytes, v6 := ip_bytes(addr)
	return range_has_bytes(r, bytes, v6)
}

// range_has_bytes tells if address bytes are inside the network of r.
range_has_bytes :: proc(r: Trusted_Range, bytes: [16]u8, v6: bool) -> bool {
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

// Internal: tells whether ch may appear in an HTTP header name token.
header_token_char :: proc "contextless" (ch: u8) -> bool {
	switch ch {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9':
		return true
	case '!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^', '_', '`', '|', '~':
		return true
	}
	return false
}

// Internal: tells whether addr lies in a trusted range of env.
is_trusted :: proc(env: ^Request_Env, addr: net.Address) -> bool {
	bytes, v6 := ip_bytes(addr)
	for r in env.trusted {
		if range_has_bytes(r, bytes, v6) {
			return true
		}
	}
	return false
}

// client_address returns the peer address of the request. A trusted proxy peer is followed
// through the proxy header from the right, stopping at the first untrusted address.
// Fails: false when there is no peer (a Unix socket, a manually built request without a
// saved blocking address). In an on_finish hook the client may already be gone; ask first.
// See: App_Options.trusted_proxies, trusted_parse
client_address :: proc(r: ^Request) -> (net.Address, bool) {
	if r == nil {
		return nil, false
	}
	if r.raw_server == nil {
		if r._block == nil {
			return nil, false
		}
		return r._block.address, r._block.has_address
	}
	if r._env == nil {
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
