package request

import "core:net"
import "core:strings"

// origin_parse splits a valid HTTP origin into its scheme and authority.
origin_parse :: proc(origin: string) -> (scheme, authority: string, ok: bool) {
	index := strings.index(origin, "://")
	if index < 0 {
		return "", "", false
	}
	scheme, authority = origin[:index], origin[index + 3:]
	if !strings.equal_fold(scheme, "http") && !strings.equal_fold(scheme, "https") {
		return "", "", false
	}
	if !authority_valid(authority) {
		return "", "", false
	}
	return scheme, authority, true
}

// authority_valid rejects characters that cannot appear in a Host authority.
authority_valid :: proc(authority: string) -> bool {
	if len(authority) == 0 {
		return false
	}
	host, port := authority, ""
	if authority[0] == '[' {
		end := strings.index_byte(authority, ']')
		if end < 0 {
			return false
		}
		_, ok := net.parse_ip6_address(authority[1:end])
		if !ok {
			return false
		}
		host = authority[:end + 1]
		if end + 1 < len(authority) {
			if authority[end + 1] != ':' {
				return false
			}
			port = authority[end + 2:]
			if len(port) == 0 {
				return false
			}
		}
	} else {
		colon := strings.index_byte(authority, ':')
		if colon >= 0 {
			host, port = authority[:colon], authority[colon + 1:]
			if len(port) == 0 {
				return false
			}
		}
		if len(host) == 0 {
			return false
		}
		for ch in transmute([]u8)host {
			switch ch {
			case 'a'..='z', 'A'..='Z', '0'..='9', '-', '.':
			case:
				return false
			}
		}
	}
	value := 0
	for ch in transmute([]u8)port {
		if ch < '0' || ch > '9' || value > 6553 {
			return false
		}
		value = value * 10 + int(ch - '0')
	}
	if value > 65535 {
		return false
	}
	return true
}

// authority_equal compares authorities with their scheme's default port.
authority_equal :: proc(a, b, scheme: string) -> bool {
	a, b := a, b
	port := ":80" if strings.equal_fold(scheme, "http") else ":443"
	if strings.has_suffix(a, port) {
		a = a[:len(a) - len(port)]
	}
	if strings.has_suffix(b, port) {
		b = b[:len(b) - len(port)]
	}
	return strings.equal_fold(a, b)
}
