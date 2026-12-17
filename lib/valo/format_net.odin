// Zero-allocation network format validators: IPv4, IPv6, email and URL.
package valo

// is_ipv4 reports whether s is a dotted decimal IPv4 without leading zeros.
@(require_results)
is_ipv4 :: proc "contextless" (s: string) -> bool {
	n := len(s)
	if n < 7 || n > 15 {
		return false
	}
	pos := 0
	for octet in 0 ..< 4 {
		if pos >= n {
			return false
		}
		start := pos
		value := 0
		digits := 0
		for pos < n && has_class(s[pos], C_DIGIT) {
			value = value * 10 + int(s[pos] - '0')
			digits += 1
			if digits > 3 || value > 255 {
				return false
			}
			pos += 1
		}
		if digits == 0 {
			return false
		}
		if digits > 1 && s[start] == '0' {
			return false
		}
		if octet < 3 {
			if pos >= n || s[pos] != '.' {
				return false
			}
			pos += 1
		}
	}
	return pos == n
}

// is_ipv6 reports whether s is an RFC 4291 IPv6 address.
@(require_results)
is_ipv6 :: proc "contextless" (s: string) -> bool {
	n := len(s)
	if n < 2 || n > 45 {
		return false
	}
	i := 0
	groups := 0
	has_comp := false
	if s[0] == ':' {
		if s[1] != ':' {
			return false
		}
		has_comp = true
		i = 2
		if i == n {
			return true
		}
		if s[i] == ':' {
			return false
		}
	}
	for i < n {
		start := i
		hex_digits := 0
		for i < n && s[i] != ':' && s[i] != '.' {
			if !has_class(s[i], C_HEX) {
				return false
			}
			hex_digits += 1
			if hex_digits > 4 {
				return false
			}
			i += 1
		}
		if i < n && s[i] == '.' {
			if !is_ipv4(s[start:]) {
				return false
			}
			groups += 2
			i = n
			break
		}
		if hex_digits == 0 {
			return false
		}
		groups += 1
		if groups > 8 {
			return false
		}
		if i < n {
			i += 1
			if i == n {
				return false
			}
			if s[i] == ':' {
				if has_comp {
					return false
				}
				has_comp = true
				i += 1
				if i == n {
					break
				}
				if s[i] == ':' {
					return false
				}
			}
		}
	}
	if has_comp {
		return groups <= 7
	}
	return groups == 8
}

@(private, require_results)
is_email_local :: proc "contextless" (s: string) -> bool {
	n := len(s)
	if n == 0 || n > 64 {
		return false
	}
	if s[0] == '.' || s[n - 1] == '.' {
		return false
	}
	prev_dot := false
	for i in 0 ..< n {
		c := s[i]
		if c == '.' {
			if prev_dot {
				return false
			}
			prev_dot = true
			continue
		}
		if !has_class(c, C_EMAIL) {
			return false
		}
		prev_dot = false
	}
	return true
}

@(private, require_results)
is_domain :: proc "contextless" (s: string, require_alpha_tld: bool) -> bool {
	n := len(s)
	if n == 0 || n > 253 {
		return false
	}
	label_start := 0
	label_count := 0
	last_label_start := 0
	for i in 0 ..= n {
		if i == n || s[i] == '.' {
			label_len := i - label_start
			if label_len == 0 || label_len > 63 {
				return false
			}
			if s[label_start] == '-' || s[i - 1] == '-' {
				return false
			}
			for j in label_start ..< i {
				c := s[j]
				if !has_class(c, C_ALNUM) && c != '-' {
					return false
				}
			}
			last_label_start = label_start
			label_count += 1
			label_start = i + 1
		}
	}
	if require_alpha_tld {
		if label_count < 2 {
			return false
		}
		tld_len := n - last_label_start
		if tld_len < 2 {
			return false
		}
		for i in last_label_start ..< n {
			if !has_class(s[i], C_ALPHA) {
				return false
			}
		}
	}
	return true
}

// is_email reports whether s is a practical dot-atom email address.
@(require_results)
is_email :: proc "contextless" (s: string) -> bool {
	n := len(s)
	if n < 3 || n > 320 {
		return false
	}
	at := -1
	for i in 0 ..< n {
		if s[i] == '@' {
			if at != -1 {
				return false
			}
			at = i
		}
	}
	if at <= 0 || at == n - 1 {
		return false
	}
	if !is_email_local(s[:at]) {
		return false
	}
	return is_domain(s[at + 1:], true)
}

@(private, require_results)
is_url_host :: proc "contextless" (s: string) -> bool {
	if len(s) == 0 || len(s) > 253 {
		return false
	}
	numeric := true
	for i in 0 ..< len(s) {
		c := s[i]
		if c == '.' {
			continue
		}
		if !has_class(c, C_DIGIT) {
			numeric = false
			break
		}
	}
	if numeric {
		return is_ipv4(s)
	}
	return is_domain(s, false)
}

@(private, require_results)
parse_url_port :: proc "contextless" (s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	value := 0
	for i in 0 ..< len(s) {
		if !has_class(s[i], C_DIGIT) {
			return false
		}
		value = value * 10 + int(s[i] - '0')
		if value > 65535 {
			return false
		}
	}
	return value >= 1
}

@(private, require_results)
is_url_authority :: proc "contextless" (authority: string) -> bool {
	if len(authority) == 0 {
		return false
	}
	if authority[0] == '[' {
		close := -1
		for i in 1 ..< len(authority) {
			if authority[i] == ']' {
				close = i
				break
			}
		}
		if close < 0 || !is_ipv6(authority[1:close]) {
			return false
		}
		after := authority[close + 1:]
		if len(after) == 0 {
			return true
		}
		if after[0] != ':' {
			return false
		}
		return parse_url_port(after[1:])
	}
	colon := -1
	for i in 0 ..< len(authority) {
		if authority[i] == ':' {
			if colon != -1 {
				return false
			}
			colon = i
		}
	}
	host := authority
	if colon >= 0 {
		host = authority[:colon]
		if !parse_url_port(authority[colon + 1:]) {
			return false
		}
	}
	return len(host) > 0 && is_url_host(host)
}

@(private, require_results)
is_url_suffix :: proc "contextless" (s: string) -> bool {
	n := len(s)
	pos := 0
	if pos < n && s[pos] == '/' {
		pos += 1
		for pos < n && s[pos] != '?' && s[pos] != '#' {
			if !has_class(s[pos], C_URL) {
				return false
			}
			pos += 1
		}
	}
	if pos < n && s[pos] == '?' {
		pos += 1
		for pos < n && s[pos] != '#' {
			if !has_class(s[pos], C_URL) {
				return false
			}
			pos += 1
		}
	}
	if pos < n && s[pos] == '#' {
		pos += 1
		for pos < n {
			if !has_class(s[pos], C_URL) {
				return false
			}
			pos += 1
		}
	}
	return pos == n
}

// is_url reports whether s is an http(s) URL with optional port and suffix.
@(require_results)
is_url :: proc "contextless" (s: string) -> bool {
	n := len(s)
	rest := 0
	if len(s) >= 7 && s[:7] == "http://" {
		rest = 7
	} else if len(s) >= 8 && s[:8] == "https://" {
		rest = 8
	} else {
		return false
	}
	if rest >= n {
		return false
	}
	authority_end := rest
	for authority_end < n {
		c := s[authority_end]
		if c == '/' || c == '?' || c == '#' {
			break
		}
		authority_end += 1
	}
	if !is_url_authority(s[rest:authority_end]) {
		return false
	}
	return is_url_suffix(s[authority_end:])
}
