package middleware


import "core:hash/xxhash"

// Etag configures the ETag middleware for GET and HEAD answers with status 200. The zero
// value makes strong tags from XXH3-64 for bodies up to 1 MiB, and answers If-None-Match with 304.
// Fails: a HEAD answer with an empty body gets no tag. A negative max_bytes is an app_error.
Etag :: struct {
	weak:      bool, // Write W/"..." weak tags when true.
	hash:      proc(data: []u8) -> u64, // Body hash for the tag. Nil uses XXH3-64.
	max_bytes: int, // Largest body that gets a tag, in bytes. 0 = 1 MiB.
	skip:      Skip, // Leaves the answer without an ETag when true. Nil never skips.
}

// ETAG_DEFAULT_MAX_BYTES is the largest body that gets an ETag when max_bytes is zero.
@(private)
ETAG_DEFAULT_MAX_BYTES :: 1024 * 1024


@(private)
Etag_Data :: struct {
	weak:      bool,
	hash:      proc(data: []u8) -> u64,
	max_bytes: int,
	skip:      Skip,
}

@(private)
Etag_Req :: struct {
	hook: Hook_Node,
	data: ^Etag_Data,
	tag:  [24]u8,
}

@(private)
etag_default_hash :: proc(data: []u8) -> u64 {
	if len(data) == 0 {
		empty: [1]u8
		return xxhash.XXH3_64_default(empty[:0])
	}
	return xxhash.XXH3_64_default(data)
}

// Internal: prepares an Etag: checks max_bytes and fills the defaults.
etag_prepare :: proc(cfg: Etag, env: ^Prepare_Env) -> Prepared {
	if cfg.max_bytes < 0 {
		return Prepared{problem = "max_bytes must not be negative"}
	}
	d, p := prepared_new(env, Etag_Data)
	if d == nil {
		return p
	}
	d.weak = cfg.weak
	d.hash = cfg.hash
	d.max_bytes = cfg.max_bytes if cfg.max_bytes > 0 else ETAG_DEFAULT_MAX_BYTES
	d.skip = cfg.skip
	return Prepared{data = d}
}

@(private)
etag_format :: proc(buf: []u8, digest: u64, weak: bool) -> string {
	digits := "0123456789abcdef"
	at := 0
	if weak {
		buf[at] = 'W'
		buf[at + 1] = '/'
		at += 2
	}
	buf[at] = '"'
	at += 1
	for i in 0 ..< 16 {
		shift := u64((15 - i) * 4)
		buf[at + i] = digits[(digest >> shift) & 0xf]
	}
	at += 16
	buf[at] = '"'
	at += 1
	return string(buf[:at])
}

@(private)
etag_strip_weak :: proc(tag: string) -> string {
	if len(tag) >= 2 && tag[0] == 'W' && tag[1] == '/' {
		return tag[2:]
	}
	return tag
}

// etag_if_none_match compares weakly: W/ on either side is ignored, and "*" matches any tag.
@(private)
etag_if_none_match :: proc(value, etag: string) -> bool {
	if len(value) == 0 {
		return false
	}
	want := etag_strip_weak(etag)
	rest := value
	for len(rest) > 0 {
		cut := len(rest)
		for i in 0 ..< len(rest) {
			if rest[i] == ',' {
				cut = i
				break
			}
		}
		item := trim_ows(rest[:cut])
		if item == "*" || etag_strip_weak(item) == want {
			return true
		}
		if cut >= len(rest) {
			break
		}
		rest = rest[cut + 1:]
	}
	return false
}

// Internal: the chain step of Etag. The tag is made in an answer hook on the final answer.
etag_run :: #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	d := (^Etag_Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	if c.method != "GET" && c.method != "HEAD" {
		return next(c)
	}
	req, err := new(Etag_Req, c.arena)
	if err != nil {
		return next(c)
	}
	req.data = d
	req.hook.answer = etag_answer
	req.hook.data = req
	hook_link(c, &req.hook)
	return next(c)
}

@(private)
etag_answer :: proc(r: ^Request, res: ^Res, data: rawptr) {
	req := (^Etag_Req)(data)
	d := req.data
	body, is_body := res.(Body)
	if !is_body {
		return
	}
	status := body.status if body.status != 0 else 200
	if status != 200 || has_resp_header(r, "ETag") {
		return
	}
	if len(body.data) > d.max_bytes {
		return
	}
	if r.method == "HEAD" && len(body.data) == 0 {
		return
	}
	hash := d.hash if d.hash != nil else etag_default_hash
	digest := hash(body.data)
	tag := etag_format(req.tag[:], digest, d.weak)
	_ = header(r, "ETag", tag)
	if etag_if_none_match(req_header(r, "If-None-Match"), tag) {
		res^ = Body{status = 304}
	}
}
