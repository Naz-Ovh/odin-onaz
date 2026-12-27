package proxy

import "onaz:net/http/parse"

// response_fast filters target headers straight into the response headers when no callback runs.
response_fast :: proc(
	pr: ^Req,
	status: int,
	headers: []parse.Header,
	conn: ^Conn_Names,
) -> Build_Error {
	r := pr.req
	base := r.resp_hdr_len
	bodyless := r.method == "HEAD" || status == 204 || status == 304
	drop_length := status == 204 || status == 304
	length_seen := false
	length_value: u64
	for h in headers {
		if !name_works(h.name) || !value_works(h.value) {
			r.resp_hdr_len = base
			return .Bad_Gateway
		}
		cls := classify_header(h.name)
		if cls == .Drop || cls == .Connection || conn_has(conn, h.name) {
			continue
		}
		if cls == .Length {
			if drop_length {
				continue
			}
			value, parsed := parse.parse_u64_decimal(h.value)
			if !parsed || (length_seen && value != length_value) {
				r.resp_hdr_len = base
				return .Bad_Gateway
			}
			if length_seen {
				continue
			}
			length_seen, length_value = true, value
		}
		if !resp_header_append(r, Resp_Header{name = h.name, value = h.value}) {
			r.resp_hdr_len = base
			return .Memory
		}
	}
	pr.resp_base = base
	pr.down_applied = true
	pr.has_length = length_seen && !bodyless
	pr.bodyless = bodyless
	return .None
}

// response_callback builds Proxy_Response, runs on_response and checks the final headers.
response_callback :: proc(
	pr: ^Req,
	status: int,
	upstream_headers: []parse.Header,
	conn: ^Conn_Names,
) -> Build_Error {
	d := pr.d
	r := pr.req
	arena := r.arena
	pr.down = Proxy_Response{status = u16(status)}
	down_headers, herr := make([dynamic]Header_Pair, 0, len(upstream_headers) + 2, arena)
	if herr != nil {
		return .Memory
	}
	pr.down.headers = down_headers
	seen_length := false
	for h in upstream_headers {
		cls := classify_header(h.name)
		if cls == .Drop || cls == .Connection || conn_has(conn, h.name) {
			continue
		}
		if cls == .Length {
			if seen_length {
				continue
			}
			seen_length = true
		}
		if _, aerr := append(&pr.down.headers, Header_Pair{name = h.name, value = h.value}); aerr != nil {
			return .Memory
		}
	}
	d.on_response(r, &pr.down)
	if pr.down.status < 200 || pr.down.status > 599 {
		return .Bad_Gateway
	}
	bodyless := r.method == "HEAD" || pr.down.status == 204 || pr.down.status == 304
	drop_length := pr.down.status == 204 || pr.down.status == 304
	conn2: Conn_Names
	if !conn_collect_pair(pr.down.headers[:], &conn2) {
		return .Bad_Gateway
	}
	kept := 0
	length_seen := false
	length_value: u64
	for h in pr.down.headers {
		if !name_works(h.name) || !value_works(h.value) {
			return .Bad_Gateway
		}
		cls := classify_header(h.name)
		if cls == .Drop || cls == .Connection || conn_has(&conn2, h.name) {
			continue
		}
		if cls == .Length {
			if drop_length {
				continue
			}
			value, parsed := parse.parse_u64_decimal(h.value)
			if !parsed || (length_seen && value != length_value) {
				return .Bad_Gateway
			}
			if length_seen {
				continue
			}
			length_seen, length_value = true, value
		}
		pr.down.headers[kept] = h
		kept += 1
	}
	if rerr := resize(&pr.down.headers, kept); rerr != nil {
		return .Memory
	}
	pr.has_length = length_seen && !bodyless
	pr.bodyless = bodyless
	return .None
}

// build_response checks target headers, runs on_response and records the answer shape.
build_response :: proc(pr: ^Req, status: int, upstream_headers: []parse.Header) -> Build_Error {
	pr.down.status = u16(status)
	conn: Conn_Names
	if !conn_collect_parse(upstream_headers, &conn) {
		return .Bad_Gateway
	}
	if pr.d.on_response == nil {
		return response_fast(pr, status, upstream_headers, &conn)
	}
	return response_callback(pr, status, upstream_headers, &conn)
}

// response_headers_apply puts the filtered response headers into the Request head.
response_headers_apply :: proc(pr: ^Req) -> bool {
	if pr.down_applied {
		return true
	}
	r := pr.req
	base := r.resp_hdr_len
	if !resp_headers_reserve(r, base + len(pr.down.headers)) {
		return false
	}
	for h in pr.down.headers {
		if !resp_header_append(r, Resp_Header{name = h.name, value = h.value}) {
			r.resp_hdr_len = base
			return false
		}
	}
	pr.resp_base = base
	pr.down_applied = true
	return true
}
