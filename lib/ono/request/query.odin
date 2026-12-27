package request

import "onaz:net/http/parse"

MAX_QUERY_PAIRS :: 256
MAX_FIELD_NAME :: 256

hex_nibble :: proc(ch: u8) -> (u8, bool) {
	switch {
	case ch >= '0' && ch <= '9':
		return ch - '0', true
	case ch >= 'a' && ch <= 'f':
		return ch - 'a' + 10, true
	case ch >= 'A' && ch <= 'F':
		return ch - 'A' + 10, true
	}
	return 0, false
}

url_decode :: proc(c: ^Request, s: string, plus_as_space := true) -> (string, bool) {
	needs_work := false
	for i in 0 ..< len(s) {
		if s[i] == '%' || (plus_as_space && s[i] == '+') {
			needs_work = true
			break
		}
	}
	if !needs_work {
		return s, true
	}
	buf := make([]u8, len(s), c.arena)
	n := 0
	i := 0
	for i < len(s) {
		ch := s[i]
		if ch == '%' {
			if i + 2 >= len(s) {
				return "", false
			}
			hi, ok_hi := hex_nibble(s[i + 1])
			lo, ok_lo := hex_nibble(s[i + 2])
			if !ok_hi || !ok_lo {
				return "", false
			}
			buf[n] = (hi << 4) | lo
			n += 1
			i += 3
		} else if plus_as_space && ch == '+' {
			buf[n] = ' '
			n += 1
			i += 1
		} else {
			buf[n] = ch
			n += 1
			i += 1
		}
	}
	return transmute(string)buf[:n], true
}

query_raw :: proc(r: ^Request, name: string) -> (string, bool) {
	q := r.query
	i := 0
	for i <= len(q) {
		j := i
		for j < len(q) && q[j] != '&' {
			j += 1
		}
		pair := q[i:j]
		if len(pair) > 0 {
			eq := -1
			for k in 0 ..< len(pair) {
				if pair[k] == '=' {
					eq = k
					break
				}
			}
			key := pair
			value := ""
			if eq >= 0 {
				key = pair[:eq]
				value = pair[eq + 1:]
			}
			if key == name {
				return value, true
			}
		}
		if j >= len(q) {
			break
		}
		i = j + 1
	}
	return "", false
}

query_segment :: proc(q: string, pos: ^int) -> (seg: string, ok: bool) {
	for pos^ <= len(q) {
		start := pos^
		j := start
		for j < len(q) && q[j] != '&' {
			j += 1
		}
		pos^ = j + 1
		if j > start {
			return q[start:j], true
		}
		if j >= len(q) {
			break
		}
	}
	return "", false
}

split_query_pair :: proc(seg: string) -> (raw_name, raw_value: string) {
	for i in 0 ..< len(seg) {
		if seg[i] == '=' {
			return seg[:i], seg[i + 1:]
		}
	}
	return seg, ""
}

Query_Pairs :: struct {
	request: ^Request,
	pos:     int,
	count:   int,
}

query_pairs :: proc(r: ^Request) -> Query_Pairs {
	return Query_Pairs{request = r}
}

query_next :: proc(it: ^Query_Pairs) -> (name: string, value: string, ok: bool) {
	r := it.request
	if r == nil || it.count >= MAX_QUERY_PAIRS {
		return "", "", false
	}
	seg, found := query_segment(r.query, &it.pos)
	if !found {
		return "", "", false
	}
	it.count += 1
	raw_name, raw_value := split_query_pair(seg)
	if len(raw_name) > MAX_FIELD_NAME {
		it.count = MAX_QUERY_PAIRS
		return "", "", false
	}
	name, value = raw_name, raw_value
	if decoded, dok := url_decode(r, raw_name, true); dok {
		name = decoded
	}
	if decoded, dok := url_decode(r, raw_value, true); dok {
		value = decoded
	}
	return name, value, true
}

req_header :: proc(c: ^Request, name: string) -> string {
	if c == nil {
		return ""
	}
	value, _ := parse.header_get(c.req_headers, name)
	return value
}

cookie :: proc(c: ^Request, name: string) -> string {
	if c == nil {
		return ""
	}
	for h in c.req_headers {
		if !eq_ci_ascii(h.name, "Cookie") {
			continue
		}
		s := h.value
		i := 0
		for i < len(s) {
			for i < len(s) && (s[i] == ' ' || s[i] == '	' || s[i] == ';') {
				i += 1
			}
			start := i
			eq := -1
			for i < len(s) && s[i] != ';' {
				if s[i] == '=' && eq < 0 {
					eq = i
				}
				i += 1
			}
			if eq >= 0 {
				k := s[start:eq]
				v_start := eq + 1
				v_end := i
				for len(k) > 0 && (k[len(k) - 1] == ' ' || k[len(k) - 1] == '\t') {
					k = k[:len(k) - 1]
				}
				for v_start < v_end && (s[v_start] == ' ' || s[v_start] == '\t') {
					v_start += 1
				}
				for v_end > v_start && (s[v_end - 1] == ' ' || s[v_end - 1] == '\t') {
					v_end -= 1
				}
				if k == name {
					return s[v_start:v_end]
				}
			}
		}
	}
	return ""
}
