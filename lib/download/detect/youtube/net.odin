package youtube

import "base:runtime"
import http "onaz:net/http"
import "core:strings"

// Small HTTP helper over onaz:net/http: follows GET redirects (5 at most),
// caps body size, and sends the given headers. Port of net.rs.

DEFAULT_USER_AGENT :: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

Http_Fetch :: struct {
	url:         string,
	method:      http.Method,
	user_agent:  string,
	referer:     string,
	cookie:      string,
	headers:     []http.Header,
	body:        []byte,
	limit:       int,
}

http_fetch :: proc(req: Http_Fetch, allocator: runtime.Allocator) -> (status: u16, body: []byte, err: Youtube_Error) {
	limit := req.limit
	if limit <= 0 {
		limit = 16 << 20
	}
	url := clone_str(req.url, context.temp_allocator)
	for redirect := 0; redirect <= 5; redirect += 1 {
		result, status_code, location, fetch_err := http_fetch_once(url, req, limit)
		if fetch_err != .None {
			return 0, nil, fetch_err
		}
		is_redirect := status_code == 301 || status_code == 302 || status_code == 303 || status_code == 307 || status_code == 308
		if is_redirect && req.method == .GET && len(location) > 0 {
			if redirect == 5 {
				return 0, nil, .Http
			}
			next_url, rerr := http.resolve_location(url, location, context.temp_allocator)
			if rerr != nil {
				return 0, nil, .Http
			}
			url = next_url
			continue
		}
		return status_code, clone_bytes(result, allocator), .None
	}
	return 0, nil, .Http
}

clone_bytes :: proc(data: []byte, allocator: runtime.Allocator) -> []byte {
	out := make([]byte, len(data), allocator)
	copy(out, data)
	return out
}

http_fetch_once :: proc(url: string, req: Http_Fetch, limit: int) -> (body: []byte, status: u16, location: string, err: Youtube_Error) {
	conn: http.Conn
	defer http.close(&conn)
	if derr := http.dial(&conn, url, context.temp_allocator); derr != nil {
		return nil, 0, "", .Http
	}
	headers := make([dynamic]http.Header, 0, context.temp_allocator)
	append_header_owned(&headers, "User-Agent", req.user_agent)
	append_header_owned(&headers, "Referer", req.referer)
	append_header_owned(&headers, "Cookie", req.cookie)
	for header in req.headers {
		append(&headers, header)
	}
	request := http.Request{method = req.method, url = url, headers = headers[:], body = req.body}
	if serr := http.send(&conn, request); serr != nil {
		return nil, 0, "", .Http
	}
	resp, rerr := http.read_head(&conn, context.temp_allocator)
	if rerr != nil {
		return nil, 0, "", .Http
	}
	status = resp.status
	location = clone_str(http.header(resp, "Location"), context.temp_allocator)
	http.free_response(resp, context.temp_allocator)
	collected := make([dynamic]byte, 0, context.temp_allocator)
	buf := make([]byte, 65536, context.temp_allocator)
	for {
		n, done, berr := http.read_body(&conn, buf)
		if berr != nil {
			return nil, 0, "", .Http
		}
		if n > 0 {
			append(&collected, ..buf[:n])
			if len(collected) > limit {
				return nil, 0, "", .Http
			}
		}
		if done {
			break
		}
	}
	return collected[:], status, location, .None
}

append_header_owned :: proc(headers: ^[dynamic]http.Header, name: string, value: string) {
	if len(value) == 0 {
		return
	}
	append(headers, http.Header{name = name, value = value})
}

// fetch_text GETs (or POSTs when body is set) and requires a 2xx answer.
fetch_text :: proc(req: Http_Fetch, allocator: runtime.Allocator) -> (string, Youtube_Error) {
	status, body, err := http_fetch(req, allocator)
	if err != .None {
		return "", err
	}
	defer delete(body, allocator)
	if status < 200 || status >= 300 {
		return "", .Http
	}
	return clone_str(string(body), allocator), .None
}

text_fetch_error :: proc(status: u16, url: string, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, url)
	strings.write_string(&b, ": HTTP ")
	write_u64_builder(&b, u64(status))
	return strings.to_string(b)
}