package proxy

import "onaz:net/http/parse"

// request_target maps the path and adds the query to the target text.
request_target :: proc(d: ^Data, r: ^Request) -> (target: string, err: Build_Error) {
	return map_target(d, r.path, r.query, r.arena)
}

// apply_host_pairs adds the Host header chosen by the settings after the client headers.
apply_host_pairs :: proc(up: ^Proxy_Request, d: ^Data, client_host: string) -> bool {
	switch d.host_mode {
	case .Target:
	case .Keep:
		if len(client_host) > 0 {
			if _, aerr := append(&up.headers, Header_Pair{name = "Host", value = client_host}); aerr != nil {
				return false
			}
		}
	case .Fixed:
		if _, aerr := append(&up.headers, Header_Pair{name = "Host", value = d.host}); aerr != nil {
			return false
		}
	}
	return true
}

// filter_client_headers walks the client headers once into out: it collects the
// Connection names, drops the hop-by-hop, length, forwarded and 100-continue headers,
// remembers the first Host, and removes what Connection names. Both request ways use it;
// the fast way writes straight into its final slice, so it allocates nothing extra.
filter_client_headers :: proc(
	out: []$T,
	headers: []parse.Header,
	conn: ^Conn_Names,
) -> (count: int, client_host: string, err: Build_Error) {
	host_count := 0
	for h in headers {
		cls := classify_header(h.name)
		if cls == .Connection {
			if !conn_collect_value(conn, h.value) {
				return 0, "", .Bad_Request
			}
			continue
		}
		if cls == .Host {
			host_count += 1
			if host_count == 1 {
				client_host = h.value
			}
			continue
		}
		if cls == .Drop || cls == .Length || cls == .Forwarded {
			continue
		}
		if cls == .Expect && expect_skip(h.name, h.value) {
			continue
		}
		out[count].name = h.name
		out[count].value = h.value
		count += 1
	}
	if host_count > 1 {
		return 0, "", .Bad_Request
	}
	if conn.count > 0 {
		kept := 0
		for i in 0 ..< count {
			if conn_has(conn, out[i].name) {
				continue
			}
			out[kept] = out[i]
			kept += 1
		}
		count = kept
	}
	return count, client_host, .None
}

// build_request_fast builds the final target header list directly when on_request is nil.
build_request_fast :: proc(pr: ^Req, r: ^Request) -> Build_Error {
	d := pr.d
	arena := r.arena
	target, terr := request_target(d, r)
	if terr != .None {
		return terr
	}
	out, oerr := make([]parse.Header, len(r.req_headers) + 4, arena)
	if oerr != nil {
		return .Memory
	}
	conn: Conn_Names
	count, client_host, ferr := filter_client_headers(out, r.req_headers, &conn)
	if ferr != .None {
		return ferr
	}
	switch d.host_mode {
	case .Target:
	case .Keep:
		if len(client_host) > 0 {
			out[count] = parse.Header{name = "Host", value = client_host}
			count += 1
		}
	case .Fixed:
		out[count] = parse.Header{name = "Host", value = d.host}
		count += 1
	}
	fwd: [3]Header_Pair
	nfwd, fok := make_forwarded(pr, r, client_host, &conn, &fwd)
	if !fok {
		return .Memory
	}
	for i in 0 ..< nfwd {
		out[count] = parse.Header{name = fwd[i].name, value = fwd[i].value}
		count += 1
	}
	pr.x.method = r.method
	pr.x.path = target
	pr.x.headers = out[:count]
	return .None
}

// final_request_headers checks the request after on_request and builds the target list.
final_request_headers :: proc(pr: ^Req, r: ^Request) -> Build_Error {
	d := pr.d
	arena := r.arena
	up := &pr.up
	if len(up.path) == 0 || !target_path_ok(up.path, d.add_depth) {
		return .Bad_Request
	}
	if len(up.method) == 0 {
		return .Bad_Gateway
	}
	for ch in transmute([]u8)up.method {
		if !header_token_char(ch) {
			return .Bad_Gateway
		}
	}
	conn2: Conn_Names
	if !conn_collect_pair(up.headers[:], &conn2) {
		return .Bad_Gateway
	}
	out, oerr := make([]parse.Header, len(up.headers), arena)
	if oerr != nil {
		return .Memory
	}
	count, final_hosts := 0, 0
	for h in up.headers {
		if !name_works(h.name) || !value_works(h.value) {
			return .Bad_Gateway
		}
		cls := classify_header(h.name)
		if cls == .Drop || cls == .Connection || cls == .Length {
			continue
		}
		if cls == .Expect && expect_skip(h.name, h.value) {
			continue
		}
		if conn_has(&conn2, h.name) {
			continue
		}
		if cls == .Host {
			final_hosts += 1
			if final_hosts > 1 {
				return .Bad_Gateway
			}
		}
		out[count] = parse.Header{name = h.name, value = h.value}
		count += 1
	}
	pr.x.method = up.method
	pr.x.path = up.path
	pr.x.headers = out[:count]
	return .None
}

// build_request builds the request, runs on_request and checks the final head.
build_request :: proc(pr: ^Req, r: ^Request) -> Build_Error {
	if pr.d.on_request == nil {
		return build_request_fast(pr, r)
	}
	d := pr.d
	arena := r.arena
	target, terr := request_target(d, r)
	if terr != .None {
		return terr
	}
	up := &pr.up
	up.method = r.method
	up.path = target
	slots := len(r.req_headers) + 6
	headers, herr := make([dynamic]Header_Pair, slots, slots, arena)
	if herr != nil {
		return .Memory
	}
	up.headers = headers
	conn: Conn_Names
	count, client_host, ferr := filter_client_headers(up.headers[:], r.req_headers, &conn)
	if ferr != .None {
		return ferr
	}
	if rerr := resize(&up.headers, count); rerr != nil {
		return .Memory
	}
	if !apply_host_pairs(up, d, client_host) {
		return .Memory
	}
	fwd: [3]Header_Pair
	nfwd, fok := make_forwarded(pr, r, client_host, &conn, &fwd)
	if !fok {
		return .Memory
	}
	for i in 0 ..< nfwd {
		if _, aerr := append(&up.headers, fwd[i]); aerr != nil {
			return .Memory
		}
	}
	d.on_request(r, up)
	return final_request_headers(pr, r)
}
