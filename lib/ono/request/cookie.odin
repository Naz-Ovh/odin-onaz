package request

import "core:strconv"
import "core:strings"

// Internal: writes value as decimal digits to b.
append_digits :: proc(b: ^strings.Builder, value: int) {
	buf: [32]u8
	text := strconv.write_int(buf[:], i64(value), 10)
	strings.write_string(b, text)
}

// set_cookie appends one Set-Cookie response header for ck. Empty attributes are left out.
// Fails: false for a nil request, an empty name, or when the arena has no memory.
// Memory: the header text is built in the request arena; ck itself is not kept.
// See: Cookie, cookie
set_cookie :: proc(r: ^Request, ck: Cookie) -> bool {
	if r == nil || len(ck.name) == 0 {
		return false
	}
	b := strings.builder_make(r.arena)
	strings.write_string(&b, ck.name)
	strings.write_byte(&b, '=')
	strings.write_string(&b, ck.value)
	if len(ck.path) > 0 {
		strings.write_string(&b, "; Path=")
		strings.write_string(&b, ck.path)
	}
	if len(ck.domain) > 0 {
		strings.write_string(&b, "; Domain=")
		strings.write_string(&b, ck.domain)
	}
	if ck.max_age > 0 {
		strings.write_string(&b, "; Max-Age=")
		append_digits(&b, ck.max_age)
	} else if ck.max_age < 0 {
		strings.write_string(&b, "; Max-Age=0")
	}
	if ck.http_only {
		strings.write_string(&b, "; HttpOnly")
	}
	if ck.secure {
		strings.write_string(&b, "; Secure")
	}
	if len(ck.same_site) > 0 {
		strings.write_string(&b, "; SameSite=")
		strings.write_string(&b, ck.same_site)
	}
	return resp_header_append(r, Resp_Header{name = "Set-Cookie", value = strings.to_string(b)})
}
