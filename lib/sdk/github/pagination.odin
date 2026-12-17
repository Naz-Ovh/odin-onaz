// Zero-allocation RFC 8288 Link parsing and GitHub rate-limit header parsing.
package github

import "base:runtime"
import "onaz:net/http"

@(private, require_results)
lower_byte :: #force_inline proc "contextless" (b: u8) -> u8 {
	if b >= 'A' && b <= 'Z' {
		return b + ('a' - 'A')
	}
	return b
}

@(private, require_results)
equal_fold :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if lower_byte(a[i]) != lower_byte(b[i]) {
			return false
		}
	}
	return true
}

@(private, require_results)
is_ows :: proc "contextless" (b: u8) -> bool {
	return b == ' ' || b == '\t'
}

@(private)
apply_link_rel :: proc(links: ^Page_Links, uri, rel_value: string) {
	if len(rel_value) == 0 || len(uri) == 0 {
		return
	}
	j := 0
	for j < len(rel_value) {
		for j < len(rel_value) && is_ows(rel_value[j]) {
			j += 1
		}
		start := j
		for j < len(rel_value) && !is_ows(rel_value[j]) {
			j += 1
		}
		token := rel_value[start:j]
		if equal_fold(token, "next") {
			if len(links.next) == 0 {
				links.next = uri
			}
		} else if equal_fold(token, "prev") || equal_fold(token, "previous") {
			if len(links.prev) == 0 {
				links.prev = uri
			}
		} else if equal_fold(token, "first") {
			if len(links.first) == 0 {
				links.first = uri
			}
		} else if equal_fold(token, "last") {
			if len(links.last) == 0 {
				links.last = uri
			}
		}
	}
}

// parse_link_header extracts next/prev/first/last targets from RFC 8288 Link
// values. Returned strings borrow header_value, and the parser allocates 0 bytes.
@(require_results)
parse_link_header :: proc(header_value: string) -> Page_Links {
	links: Page_Links
	s := header_value
	n := len(s)
	i := 0
	for i < n {
		for i < n && (is_ows(s[i]) || s[i] == ',') {
			i += 1
		}
		if i >= n {
			break
		}
		if s[i] != '<' {
			for i < n && s[i] != ',' {
				i += 1
			}
			continue
		}
		i += 1
		uri_start := i
		for i < n && s[i] != '>' {
			i += 1
		}
		if i >= n {
			break
		}
		uri := s[uri_start:i]
		i += 1
		rel_value := ""
		for i < n {
			for i < n && is_ows(s[i]) {
				i += 1
			}
			if i >= n || s[i] == ',' {
				break
			}
			if s[i] != ';' {
				for i < n && s[i] != ',' {
					i += 1
				}
				break
			}
			i += 1
			for i < n && is_ows(s[i]) {
				i += 1
			}
			name_start := i
			for i < n && s[i] != '=' && s[i] != ';' && s[i] != ',' && !is_ows(s[i]) {
				i += 1
			}
			name := s[name_start:i]
			for i < n && is_ows(s[i]) {
				i += 1
			}
			if i < n && s[i] == '=' {
				i += 1
				for i < n && is_ows(s[i]) {
					i += 1
				}
				if i < n && s[i] == '"' {
					i += 1
					val_start := i
					for i < n && s[i] != '"' {
						if s[i] == '\\' && i + 1 < n {
							i += 2
						} else {
							i += 1
						}
					}
					val := s[val_start:i]
					if i < n {
						i += 1
					}
					if equal_fold(name, "rel") {
						rel_value = val
					}
				} else {
					val_start := i
					for i < n && s[i] != ';' && s[i] != ',' && !is_ows(s[i]) {
						i += 1
					}
					if equal_fold(name, "rel") {
						rel_value = s[val_start:i]
					}
				}
			}
		}
		apply_link_rel(&links, uri, rel_value)
	}
	return links
}

@(private, require_results)
parse_uint_header :: proc(text: string) -> (value: u64, ok: bool) {
	start := 0
	end := len(text)
	for start < end && is_ows(text[start]) {
		start += 1
	}
	for end > start && is_ows(text[end - 1]) {
		end -= 1
	}
	if start >= end {
		return 0, false
	}
	for i in start ..< end {
		c := text[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		digit := u64(c - '0')
		if value > (max(u64) - digit) / 10 {
			return 0, false
		}
		value = value * 10 + digit
	}
	return value, true
}

@(private, require_results)
header_text :: proc(headers: []http.Header, name: string) -> string {
	for h in headers {
		if equal_fold(h.name, name) {
			return h.value
		}
	}
	return ""
}

// parse_rate_limit_headers extracts GitHub rate-limit and Retry-After headers.
@(require_results)
parse_rate_limit_headers :: proc(headers: []http.Header) -> Rate_Limit {
	rate: Rate_Limit
	if text := header_text(headers, "X-RateLimit-Limit"); len(text) > 0 {
		if v, ok := parse_uint_header(text); ok && v <= u64(max(int)) {
			rate.limit = int(v)
		}
	}
	if text := header_text(headers, "X-RateLimit-Remaining"); len(text) > 0 {
		if v, ok := parse_uint_header(text); ok && v <= u64(max(int)) {
			rate.remaining = int(v)
		}
	}
	if text := header_text(headers, "X-RateLimit-Used"); len(text) > 0 {
		if v, ok := parse_uint_header(text); ok && v <= u64(max(int)) {
			rate.used = int(v)
		}
	}
	if text := header_text(headers, "X-RateLimit-Reset"); len(text) > 0 {
		if v, ok := parse_uint_header(text); ok && v <= u64(max(i64)) {
			rate.reset_unix = i64(v)
		}
	}
	if text := header_text(headers, "Retry-After"); len(text) > 0 {
		if v, ok := parse_uint_header(text); ok && v <= u64(max(i64)) {
			rate.retry_after_sec = i64(v)
		}
	}
	return rate
}

@(private, require_results)
clone_string :: proc(s: string, allocator: runtime.Allocator) -> (string, Error) {
	if len(s) == 0 {
		return "", .None
	}
	buf, aerr := make([]u8, len(s), allocator)
	if aerr != nil {
		return "", .Out_Of_Memory
	}
	copy(buf, s)
	return string(buf), .None
}

// clone_page_links copies every present target with allocator.
@(require_results)
clone_page_links :: proc(links: Page_Links, allocator: runtime.Allocator) -> (Page_Links, Error) {
	out: Page_Links
	out.next, _ = clone_string(links.next, allocator)
	if len(links.next) > 0 && len(out.next) == 0 {
		page_links_destroy(&out, allocator)
		return {}, .Out_Of_Memory
	}
	out.prev, _ = clone_string(links.prev, allocator)
	if len(links.prev) > 0 && len(out.prev) == 0 {
		page_links_destroy(&out, allocator)
		return {}, .Out_Of_Memory
	}
	out.first, _ = clone_string(links.first, allocator)
	if len(links.first) > 0 && len(out.first) == 0 {
		page_links_destroy(&out, allocator)
		return {}, .Out_Of_Memory
	}
	out.last, _ = clone_string(links.last, allocator)
	if len(links.last) > 0 && len(out.last) == 0 {
		page_links_destroy(&out, allocator)
		return {}, .Out_Of_Memory
	}
	return out, .None
}

// page_links_destroy frees links owned by request_raw's allocator.
page_links_destroy :: proc(links: ^Page_Links, allocator := context.allocator) {
	if links == nil {
		return
	}
	free_string(links.next, allocator)
	free_string(links.prev, allocator)
	free_string(links.first, allocator)
	free_string(links.last, allocator)
	links^ = {}
}
