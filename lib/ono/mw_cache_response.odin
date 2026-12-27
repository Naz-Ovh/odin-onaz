package ono

import "core:crypto"
import "core:mem"

// A Saved_Response is the full answer that the response cache and the idempotency store keep:
// status, body, content type, location and checked fixed header lines. The bytes belong to the
// store and are copied once when the answer is made.

@(private)
Saved_Response :: struct {
	status:       u16,
	content_type: []u8,
	location:     []u8,
	body:         []u8,
	headers:      []Static_Header,
}

// saved_copy_slice copies src into a new slice of alloc, or returns an empty slice for empty input.
@(private)
saved_copy_slice :: proc(src: []u8, alloc: mem.Allocator) -> ([]u8, bool) {
	if len(src) == 0 {
		return nil, true
	}
	buf, err := make([]u8, len(src), alloc)
	if err != nil {
		return nil, false
	}
	copy(buf, src)
	return buf, true
}

// saved_response_bytes counts the bytes that a saved response owns.
@(private)
saved_response_bytes :: proc(s: Saved_Response) -> int {
	n := len(s.content_type) + len(s.location) + len(s.body)
	n += len(s.headers) * size_of(Static_Header)
	for h in s.headers {
		n += len(h.line)
	}
	return n
}

// saved_response_free releases every owned slice of a saved response.
@(private)
saved_response_free :: proc(s: ^Saved_Response, alloc: mem.Allocator) {
	if s == nil {
		return
	}
	if len(s.content_type) > 0 {
		delete(s.content_type, alloc)
	}
	if len(s.location) > 0 {
		delete(s.location, alloc)
	}
	if len(s.body) > 0 {
		delete(s.body, alloc)
	}
	for h in s.headers {
		if len(h.line) > 0 {
			delete(h.line, alloc)
		}
	}
	if len(s.headers) > 0 {
		delete(s.headers, alloc)
	}
	s^ = {}
}

// resp_headers_snapshot copies the response headers that exist now, for a middleware that must
// keep only the headers that are added or changed later in this request.
@(private)
resp_headers_snapshot :: proc(r: ^Request, alloc: mem.Allocator) -> ([]Resp_Header, bool) {
	raw := resp_headers(r)
	if len(raw) == 0 {
		return nil, true
	}
	snapshot, err := make([]Resp_Header, len(raw), alloc)
	if err != nil {
		return nil, false
	}
	copy(snapshot, raw)
	return snapshot, true
}

// resp_header_unchanged tells if the current header is the same as its baseline entry.
@(private)
resp_header_unchanged :: proc(base, current: Resp_Header) -> bool {
	return eq_ci_ascii(base.name, current.name) && base.value == current.value
}

// saved_response_build copies the Body of res and the response headers that were added or changed
// after baseline into alloc. Header names in skip are left out; headers that static_header refuses
// are dropped as the engine would.
@(private)
saved_response_build :: proc(
	r: ^Request,
	res: ^Res,
	alloc: mem.Allocator,
	skip: []string,
	baseline: []Resp_Header,
) -> (saved: Saved_Response, ok: bool) {
	body, is_body := res^.(Body)
	if !is_body {
		return {}, false
	}
	status := body.status
	if status == 0 {
		status = 200
	}
	saved.status = status
	saved.content_type, ok = saved_copy_slice(transmute([]u8)body.content_type, alloc)
	if !ok {
		return {}, false
	}
	saved.location, ok = saved_copy_slice(transmute([]u8)body.location, alloc)
	if !ok {
		saved_response_free(&saved, alloc)
		return {}, false
	}
	saved.body, ok = saved_copy_slice(body.data, alloc)
	if !ok {
		saved_response_free(&saved, alloc)
		return {}, false
	}
	raw := resp_headers(r)
	if len(raw) > 0 {
		arr, aerr := make([]Static_Header, len(raw), alloc)
		if aerr != nil {
			saved_response_free(&saved, alloc)
			return {}, false
		}
		saved.headers = arr
		for h, i in raw {
			if len(h.name) == 0 {
				continue
			}
			if i < len(baseline) && resp_header_unchanged(baseline[i], h) {
				continue
			}
			skipped := false
			for name in skip {
				if eq_ci_ascii(h.name, name) {
					skipped = true
					break
				}
			}
			if skipped {
				continue
			}
			prepared, pok := static_header(h.name, h.value, alloc)
			if !pok {
				continue
			}
			saved.headers[i] = prepared
		}
	}
	return saved, true
}

// saved_response_clone_inline copies a saved response into caller buffers, for a small replay that
// then needs no allocation.
@(private)
saved_response_clone_inline :: proc(s: Saved_Response, bytes: []u8, headers: []Static_Header) -> (cloned: Saved_Response, ok: bool) {
	total := len(s.content_type) + len(s.location) + len(s.body)
	for h in s.headers {
		total += len(h.line)
	}
	if total > len(bytes) || len(s.headers) > len(headers) {
		return {}, false
	}
	offset := 0
	ct_end := offset + len(s.content_type)
	copy(bytes[offset:ct_end], s.content_type)
	if len(s.content_type) > 0 {
		cloned.content_type = bytes[offset:ct_end]
	}
	offset = ct_end
	loc_end := offset + len(s.location)
	copy(bytes[offset:loc_end], s.location)
	if len(s.location) > 0 {
		cloned.location = bytes[offset:loc_end]
	}
	offset = loc_end
	body_end := offset + len(s.body)
	copy(bytes[offset:body_end], s.body)
	if len(s.body) > 0 {
		cloned.body = bytes[offset:body_end]
	}
	offset = body_end
	if len(s.headers) > 0 {
		for i in 0 ..< len(s.headers) {
			headers[i] = {}
		}
		cloned.headers = headers[:len(s.headers)]
	}
	for h, i in s.headers {
		if len(h.line) == 0 {
			continue
		}
		line_end := offset + len(h.line)
		copy(bytes[offset:line_end], transmute([]u8)h.line)
		cloned.headers[i] = Static_Header{line = string(bytes[offset:line_end]), name_len = h.name_len}
		offset = line_end
	}
	cloned.status = s.status
	return cloned, true
}

// saved_response_clone_arena copies a saved response into an arena in one buffer and one header
// array, for a replay that must not keep the store locked or point at memory another thread may
// evict.
@(private)
saved_response_clone_arena :: proc(s: Saved_Response, alloc: mem.Allocator) -> (cloned: Saved_Response, ok: bool) {
	total := len(s.content_type) + len(s.location) + len(s.body)
	for h in s.headers {
		total += len(h.line)
	}
	offset := 0
	if total > 0 {
		buf, err := make([]u8, total, alloc)
		if err != nil {
			return {}, false
		}
		ct_end := offset + len(s.content_type)
		copy(buf[offset:ct_end], s.content_type)
		if len(s.content_type) > 0 {
			cloned.content_type = buf[offset:ct_end]
		}
		offset = ct_end
		loc_end := offset + len(s.location)
		copy(buf[offset:loc_end], s.location)
		if len(s.location) > 0 {
			cloned.location = buf[offset:loc_end]
		}
		offset = loc_end
		body_end := offset + len(s.body)
		copy(buf[offset:body_end], s.body)
		if len(s.body) > 0 {
			cloned.body = buf[offset:body_end]
		}
		offset = body_end
		if len(s.headers) > 0 {
			arr, aerr := make([]Static_Header, len(s.headers), alloc)
			if aerr != nil {
				return {}, false
			}
			cloned.headers = arr
			for h, i in s.headers {
				if len(h.line) == 0 {
					continue
				}
				line_end := offset + len(h.line)
				copy(buf[offset:line_end], transmute([]u8)h.line)
				cloned.headers[i] = Static_Header{line = string(buf[offset:line_end]), name_len = h.name_len}
				offset = line_end
			}
		}
	} else if len(s.headers) > 0 {
		arr, aerr := make([]Static_Header, len(s.headers), alloc)
		if aerr != nil {
			return {}, false
		}
		cloned.headers = arr
		for h, i in s.headers {
			if len(h.line) > 0 {
				cloned.headers[i] = h
			}
		}
	}
	cloned.status = s.status
	return cloned, true
}

// saved_response_apply puts the fixed headers of a saved response on the request and returns the
// Body to send. The slices of s must stay valid until the answer is sent.
@(private)
saved_response_body :: proc(r: ^Request, s: Saved_Response) -> Body {
	for h in s.headers {
		if len(h.line) > 0 {
			_ = header_static(r, h)
		}
	}
	body := Body{status = s.status}
	if len(s.content_type) > 0 {
		body.content_type = string(s.content_type)
	}
	if len(s.location) > 0 {
		body.location = string(s.location)
	}
	if len(s.body) > 0 {
		body.data = s.body
	}
	return body
}

// mw_resp_header returns the value of a response header that was set on the request.
@(private)
mw_resp_header :: proc(r: ^Request, name: string) -> (string, bool) {
	if r == nil {
		return "", false
	}
	for h in resp_headers(r) {
		if eq_ci_ascii(h.name, name) {
			return h.value, true
		}
	}
	return "", false
}

// random_seed_u64 returns a random hash seed for one store.
@(private)
random_seed_u64 :: proc() -> u64 {
	bytes: [8]u8
	when crypto.HAS_RAND_BYTES {
		crypto.rand_bytes(bytes[:])
	} else {
		bytes = [8]u8{0x9e, 0x37, 0x79, 0xb9, 0x7f, 0x4a, 0x7c, 0x15}
	}
	return u64(bytes[0]) | u64(bytes[1]) << 8 | u64(bytes[2]) << 16 | u64(bytes[3]) << 24 |
		u64(bytes[4]) << 32 | u64(bytes[5]) << 40 | u64(bytes[6]) << 48 | u64(bytes[7]) << 56
}
