package ono_compress



import "core:compress/deflate"
import "core:strconv"
import "core:strings"
import zstdpkg "onaz:compress/zstd"

// Encoding is one content coding that the compression middleware can send.

// Internal: the smallest body compressed when Config.min_bytes is 0, in bytes.
MIN_BYTES :: 256

// Internal: the media types compressed when Config.types is empty.
DEFAULT_TYPES := [?]string{
	"text/*",
	"application/json",
	"application/javascript",
	"application/x-javascript",
	"application/xml",
	"application/xhtml+xml",
	"application/rss+xml",
	"application/atom+xml",
	"image/svg+xml",
	"application/*+json",
	"application/*+xml",
	"application/x-www-form-urlencoded",
}

// Types that are already compressed, or are binary media that must stay as they are.
COMPRESSED_TYPES := [?]string{
	"image/png",
	"image/jpeg",
	"image/gif",
	"image/webp",
	"image/avif",
	"image/heic",
	"image/heif",
	"image/tiff",
	"image/bmp",
	"image/x-icon",
	"video/*",
	"audio/*",
	"font/woff",
	"font/woff2",
	"application/zip",
	"application/gzip",
	"application/x-gzip",
	"application/zstd",
	"application/x-zstd",
	"application/x-bzip2",
	"application/x-xz",
	"application/x-7z-compressed",
	"application/x-rar-compressed",
	"application/br",
	"application/x-br",
	"application/pdf",
	"application/octet-stream",
}

// Config configures the compression middleware. The zero value compresses a Body of at
// least MIN_BYTES bytes for the types that gain by it, with zstd preferred over gzip.
// encodings is the server preference order; level 0 selects the defaults (3 for zstd, gzip default).
// types lists media types with an optional `*`, such as `text/*` or `application/*+json`.

// compress is the compression middleware with its zero-value settings.

// Type_Pattern is one media type pattern: a prefix, a suffix and an optional `*` between.



// Zstd_Slot is one zstd encoder of a loop, sized for max_input bytes (0 means any size).

// Loop is the compressor state of one loop: reusable zstd encoders by answer size and one
// deflate state. Small answers keep small tables, so a frame does not clear the full tables.

// Data is the prepared state of the compression middleware.

// compress_prepare checks the settings and builds the fixed headers and type patterns.
prepare :: proc(cfg: Config, env: ^Prepare_Env) -> Prepared {
	d, p := prepared_new(env, Data)
	if d == nil {
		return p
	}
	d.skip = cfg.skip
	if cfg.level < 0 || cfg.level > 10 {
		return Prepared{problem = "level must be between 0 and 10"}
	}
	if cfg.min_bytes < 0 {
		return Prepared{problem = "min_bytes must not be negative"}
	}
	d.min_bytes = cfg.min_bytes if cfg.min_bytes > 0 else MIN_BYTES
	d.zstd_level = cfg.level if cfg.level != 0 else zstdpkg.DEFAULT_LEVEL
	d.gzip_level = deflate.Deflate_Level(cfg.level) if cfg.level != 0 else deflate.Deflate_Level.Default
	if problem := encodings(d, cfg.encodings, env); len(problem) > 0 {
		return Prepared{problem = problem}
	}
	if problem := types(d, cfg.types, env); len(problem) > 0 {
		return Prepared{problem = problem}
	}
	compressed := make([]Type_Pattern, len(COMPRESSED_TYPES), env.allocator)
	if compressed == nil && len(COMPRESSED_TYPES) > 0 {
		return Prepared{problem = "out of memory"}
	}
	for text, i in COMPRESSED_TYPES {
		compressed[i] = type_pattern(text)
	}
	d.compressed = compressed
	ok := true
	if d.enc_zstd, ok = static_header("Content-Encoding", "zstd", env.allocator); !ok {
		return Prepared{problem = "out of memory"}
	}
	if d.enc_gzip, ok = static_header("Content-Encoding", "gzip", env.allocator); !ok {
		return Prepared{problem = "out of memory"}
	}
	if d.vary, ok = static_header("Vary", "Accept-Encoding", env.allocator); !ok {
		return Prepared{problem = "out of memory"}
	}
	part := Loop_Part{make = loop_make, sweep = loop_sweep, destroy = loop_destroy}
	slot, les := loop_part_add(env, d, part)
	if !les {
		return Prepared{problem = "out of memory"}
	}
	d.loop_slot = slot
	return Prepared{data = d}
}

// encodings copies the configured encodings, with the default order when empty.
encodings :: proc(d: ^Data, requested: []Encoding, env: ^Prepare_Env) -> string {
	if len(requested) == 0 {
		list, err := make([]Encoding, 2, env.allocator)
		if err != nil {
			return "out of memory"
		}
		list[0] = .Zstd
		list[1] = .Gzip
		d.encodings = list
		return ""
	}
	list, err := make([]Encoding, len(requested), env.allocator)
	if err != nil {
		return "out of memory"
	}
	for enc, i in requested {
		switch enc {
		case .Zstd, .Gzip:
		case:
			return "unknown encoding"
		}
		for j in 0 ..< i {
			if list[j] == enc {
				return "an encoding is listed twice"
			}
		}
		list[i] = enc
	}
	d.encodings = list
	return ""
}

// types parses the media type patterns, or the default list when none are given.
types :: proc(d: ^Data, requested: []string, env: ^Prepare_Env) -> string {
	source := requested
	list: []Type_Pattern
	if len(requested) == 0 {
		list = make([]Type_Pattern, len(DEFAULT_TYPES), env.allocator)
		if list == nil && len(DEFAULT_TYPES) > 0 {
			return "out of memory"
		}
		for text, i in DEFAULT_TYPES {
			list[i] = type_pattern(text)
		}
		d.types = list
		return ""
	}
	list = make([]Type_Pattern, len(source), env.allocator)
	if list == nil {
		return "out of memory"
	}
	for text, i in source {
		if problem := type_check(text); len(problem) > 0 {
			return problem
		}
		buf, ok := saved_copy_slice(transmute([]u8)text, env.allocator)
		if !ok {
			return "out of memory"
		}
		list[i] = type_pattern(string(buf))
	}
	d.types = list
	return ""
}

// type_check refuses a media type pattern that can never match a type.
type_check :: proc(text: string) -> string {
	if len(text) == 0 {
		return "a media type must not be empty"
	}
	stars := 0
	slashes := 0
	slash_pos := -1
	for i in 0 ..< len(text) {
		ch := text[i]
		if ch <= ' ' || ch >= 0x7f || ch == ';' {
			return "a media type has a character that is not allowed"
		}
		if ch == '/' {
			slashes += 1
			if slash_pos < 0 {
				slash_pos = i
			}
		}
		if ch == '*' {
			stars += 1
		}
	}
	if slashes != 1 {
		return "a media type looks like text/plain or text/*"
	}
	if stars > 1 {
		return "a media type has more than one wildcard"
	}
	if stars == 1 {
		star := strings.index_byte(text, '*')
		if star <= slash_pos || strings.index_byte(text[star + 1:], '/') >= 0 {
			return "a wildcard media type looks like text/* or application/*+json"
		}
	}
	return ""
}

// type_pattern splits a checked media type into its prefix and suffix.
type_pattern :: proc(text: string) -> Type_Pattern {
	star := strings.index_byte(text, '*')
	if star < 0 {
		return Type_Pattern{prefix = text}
	}
	return Type_Pattern{prefix = text[:star], suffix = text[star + 1:], wildcard = true}
}

// compress_run puts the answer hook in place for every request, because Vary belongs to the type.
run :: #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	d := (^Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	_ = on_answer(c, answer, d)
	return next(c)
}

// answer compresses the final answer when its type, size, status and headers allow it.
answer :: proc(r: ^Request, res: ^Res, data: rawptr) {
	d := (^Data)(data)
	body, is_body := res^.(Body)
	if !is_body {
		return
	}
	status := body.status
	if status == 0 {
		status = 200
	}
	if status == 204 || status == 304 || status == 206 {
		return
	}
	content_type := body.content_type
	if value, has := mw_resp_header(r, "Content-Type"); has {
		content_type = value
	}
	if !type_allowed(d, content_type) {
		return
	}
	add_encoding_vary(r, d)
	if len(body.data) < d.min_bytes {
		return
	}
	if has_resp_header(r, "Content-Encoding") {
		return
	}
	if no_transform(r) {
		return
	}
	encoding, accepted := pick_encoding(d, req_header(r, "Accept-Encoding"))
	if !accepted {
		return
	}
	loop := (^Loop)(loop_state(r, d.loop_slot))
	if loop == nil {
		return
	}
	packed, packed_ok := pack(d, loop, encoding, body.data, r.arena)
	if !packed_ok || len(packed) >= len(body.data) {
		return
	}
	switch encoding {
	case .Zstd:
		_ = header_static(r, d.enc_zstd)
	case .Gzip:
		_ = header_static(r, d.enc_gzip)
	}
	weaken_etag(r)
	if _, has_length := mw_resp_header(r, "Content-Length"); has_length {
		buf, err := make([]u8, 24, r.arena)
		if err == nil {
			text := strconv.write_int(buf, i64(len(packed)), 10)
			_ = header(r, "Content-Length", string(text))
		}
	}
	body.data = packed
	res^ = body
}

// add_encoding_vary adds Accept-Encoding to Vary, using the prepared header when it is alone.
add_encoding_vary :: proc(r: ^Request, d: ^Data) {
	for &h in resp_headers(r) {
		if eq_ci_ascii(h.name, "Vary") {
			add_vary(r, "Accept-Encoding")
			return
		}
	}
	_ = header_static(r, d.vary)
}

// no_transform tells if the request or the answer asks for no transformation.
no_transform :: proc(r: ^Request) -> bool {
	if header_list_contains(req_header(r, "Cache-Control"), "no-transform") {
		return true
	}
	for h in resp_headers(r) {
		if eq_ci_ascii(h.name, "Cache-Control") && header_list_contains(h.value, "no-transform") {
			return true
		}
	}
	return false
}

// weaken_etag turns a strong ETag of the answer into a weak one, as compression changes
// the bytes but not the representation.
weaken_etag :: proc(r: ^Request) {
	value, has := mw_resp_header(r, "ETag")
	if !has || len(value) == 0 || value == "*" {
		return
	}
	if len(value) >= 2 && value[0] == 'W' && value[1] == '/' {
		return
	}
	buf, err := make([]u8, len(value) + 2, r.arena)
	if err != nil {
		return
	}
	buf[0], buf[1] = 'W', '/'
	copy(buf[2:], transmute([]u8)value)
	_ = header(r, "ETag", string(buf))
}

// type_allowed tells if a media type is one that gains by compression.
type_allowed :: proc(d: ^Data, content_type: string) -> bool {
	ct := media_type(content_type)
	if len(ct) == 0 {
		return false
	}
	for pat in d.compressed {
		if pattern_matches(pat, ct) {
			return false
		}
	}
	for pat in d.types {
		if pattern_matches(pat, ct) {
			return true
		}
	}
	return false
}

// media_type returns the bare media type, without parameters and surrounding space.
media_type :: proc(content_type: string) -> string {
	text := content_type
	for i in 0 ..< len(text) {
		if text[i] == ';' {
			text = text[:i]
			break
		}
	}
	return trim_ows(text)
}

// pattern_matches matches a media type against a pattern, ignoring letter case.
pattern_matches :: proc(pat: Type_Pattern, text: string) -> bool {
	if !pat.wildcard {
		return eq_ci_ascii(text, pat.prefix)
	}
	if len(text) < len(pat.prefix) + len(pat.suffix) {
		return false
	}
	if !eq_ci_ascii(text[:len(pat.prefix)], pat.prefix) {
		return false
	}
	return eq_ci_ascii(text[len(text) - len(pat.suffix):], pat.suffix)
}
