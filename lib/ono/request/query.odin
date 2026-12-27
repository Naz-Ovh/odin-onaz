package request

import "onaz:net/http/parse"

// MAX_QUERY_PAIRS caps the pairs query, query_all and valid_query read. More are refused or cut.
MAX_QUERY_PAIRS :: 256

// MAX_FIELD_NAME caps a query, form or param name length, in bytes. Longer names end the walk.
MAX_FIELD_NAME :: 256

// Internal: the value of one hexadecimal digit, or false when ch is none.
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

// url_decode decodes percent escapes in s and, when plus_as_space is true, '+' as a space.
// Fails: false on a bad or short percent escape. The request arena holds the result.
// Memory: valid until the request ends. A text without escapes is returned as-is.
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

// Internal: the still-encoded value of the first query pair with name, and whether it exists.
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

// Internal: the next non-empty &-separated segment of a query string, advancing pos past it.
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

// Internal: splits one query segment at its first '='. Without one the value is empty.
split_query_pair :: proc(seg: string) -> (raw_name, raw_value: string) {
	for i in 0 ..< len(seg) {
		if seg[i] == '=' {
			return seg[:i], seg[i + 1:]
		}
	}
	return seg, ""
}

// Query_Pairs walks the decoded pairs of a query. Make one with query_pairs.
// See: query_pairs, query_next, query_all
Query_Pairs :: struct {
	request: ^Request,
	pos:     int,
	count:   int,
}

// query_pairs starts a walk over every name and value of the query, decoded and in order.
// Use: pairs := ono.query_pairs(c); for name, value in ono.query_next(&pairs) { ... }
// See: Query_Pairs, query_next, query_all
query_pairs :: proc(r: ^Request) -> Query_Pairs {
	return Query_Pairs{request = r}
}

// query_next returns the next decoded pair, or false when the walk ends. The walk ends
// after MAX_QUERY_PAIRS pairs and at a name longer than MAX_FIELD_NAME. A bad percent
// escape keeps the raw text.
// Memory: the texts live until the request ends.
// See: query_pairs, query_all, query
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

// req_header returns the first request header value with name, ignoring case, or "".
// Memory: points into the request head; valid until the request ends.
// See: header, cookie, query
req_header :: proc(c: ^Request, name: string) -> string {
	if c == nil {
		return ""
	}
	value, _ := parse.header_get(c.req_headers, name)
	return value
}

// cookie returns the value of the named request cookie, or "" when there is none.
// Memory: points into the request head; valid until the request ends.
// See: set_cookie, req_header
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
