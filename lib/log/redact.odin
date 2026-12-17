package applog

// URL redaction for log lines and start args: scheme + host +
// path only, no userinfo, query or fragment.

// redact_url writes scheme://host/path (no userinfo, query, or
// fragment) into buf and returns it as a string borrowing buf.
// Without a scheme it strips query/fragment and any userinfo in the
// first segment. Output is truncated at len(buf).
redact_url :: proc(url: string, buf: []byte) -> string {
	at := 0
	emit := proc(buf: []byte, at: ^int, text: string) {
		for i in 0 ..< len(text) {
			if at^ < len(buf) {
				buf[at^] = text[i]
				at^ += 1
			}
		}
	}
	end := len(url)
	for i in 0 ..< len(url) {
		if url[i] == '?' || url[i] == '#' {
			end = i
			break
		}
	}
	body := url[:end]
	has_scheme := false
	scheme_end := -1
	for i in 0 ..< len(body) - 2 {
		if body[i] == ':' && body[i + 1] == '/' && body[i + 2] == '/' {
			scheme_end = i
			has_scheme = true
			break
		}
	}
	rest := body
	if has_scheme {
		emit(buf, &at, body[:scheme_end + 3])
		rest = body[scheme_end + 3:]
	}
	authority_end := len(rest)
	for i in 0 ..< len(rest) {
		if rest[i] == '/' {
			authority_end = i
			break
		}
	}
	authority := rest[:authority_end]
	host := authority
	for i in 0 ..< len(authority) {
		if authority[i] == '@' {
			host = authority[i + 1:]
		}
	}
	emit(buf, &at, host)
	emit(buf, &at, rest[authority_end:])
	return string(buf[:at])
}
