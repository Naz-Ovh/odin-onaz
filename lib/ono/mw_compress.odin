package ono

import "core:compress/deflate"
import "core:mem"
import "core:strconv"
import "core:strings"
import zstdpkg "onaz:compress/zstd"

// Encoding is one content coding that the compression middleware can send.
Encoding :: enum u8 {
	Zstd,
	Gzip,
}

COMPRESS_MIN_BYTES :: 256

@(private)
COMPRESS_DEFAULT_TYPES := [?]string{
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
@(private)
COMPRESS_COMPRESSED_TYPES := [?]string{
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

// Compress_Config configures the compression middleware. The zero value compresses a Body of at
// least COMPRESS_MIN_BYTES bytes for the types that gain by it, with zstd preferred over gzip.
// encodings is the server preference order; level 0 selects the defaults (3 for zstd, gzip default).
// types lists media types with an optional `*`, such as `text/*` or `application/*+json`.
Compress_Config :: struct {
	skip:      Skip,
	encodings: []Encoding,
	level:     int,
	min_bytes: int,
	types:     []string,
}

// compress is the compression middleware with its zero-value settings.
compress :: Compress_Config{}

// Compress_Type_Pattern is one media type pattern: a prefix, a suffix and an optional `*` between.
@(private)
Compress_Type_Pattern :: struct {
	prefix:   string,
	suffix:   string,
	wildcard: bool,
}

@(private)
COMPRESS_ZSTD_SMALL_MAX :: 2048

@(private)
COMPRESS_ZSTD_MEDIUM_MAX :: 16384

// Compress_Zstd_Slot is one zstd encoder of a loop, sized for max_input bytes (0 means any size).
@(private)
Compress_Zstd_Slot :: struct {
	enc:       zstdpkg.Encoder,
	ready:     bool,
	max_input: int,
}

// Compress_Loop is the compressor state of one loop: reusable zstd encoders by answer size and one
// deflate state. Small answers keep small tables, so a frame does not clear the full tables.
@(private)
Compress_Loop :: struct {
	allocator: mem.Allocator,
	used:      bool,
	zstd:      [3]Compress_Zstd_Slot,
	gzip:      ^deflate.Deflate,
}

// Compress_Data is the prepared state of the compression middleware.
@(private)
Compress_Data :: struct {
	skip:                Skip,
	encodings:           []Encoding,
	zstd_level:          int,
	gzip_level:          deflate.Deflate_Level,
	min_bytes:           int,
	loop_slot:           int,
	types:               []Compress_Type_Pattern,
	compressed:          []Compress_Type_Pattern,
	enc_zstd:            Static_Header,
	enc_gzip:            Static_Header,
	vary:                Static_Header,
}

// compress_prepare checks the settings and builds the fixed headers and type patterns.
@(private)
compress_prepare :: proc(cfg: Compress_Config, env: ^Prepare_Env) -> Prepared {
	d, p := prepared_new(env, Compress_Data)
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
	d.min_bytes = cfg.min_bytes if cfg.min_bytes > 0 else COMPRESS_MIN_BYTES
	d.zstd_level = cfg.level if cfg.level != 0 else zstdpkg.DEFAULT_LEVEL
	d.gzip_level = deflate.Deflate_Level(cfg.level) if cfg.level != 0 else deflate.Deflate_Level.Default
	if problem := compress_encodings(d, cfg.encodings, env); len(problem) > 0 {
		return Prepared{problem = problem}
	}
	if problem := compress_types(d, cfg.types, env); len(problem) > 0 {
		return Prepared{problem = problem}
	}
	compressed := make([]Compress_Type_Pattern, len(COMPRESS_COMPRESSED_TYPES), env.allocator)
	if compressed == nil && len(COMPRESS_COMPRESSED_TYPES) > 0 {
		return Prepared{problem = "out of memory"}
	}
	for text, i in COMPRESS_COMPRESSED_TYPES {
		compressed[i] = compress_type_pattern(text)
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
	part := Loop_Part{make = compress_loop_make, sweep = compress_loop_sweep, destroy = compress_loop_destroy}
	slot, les := loop_part_add(env, d, part)
	if !les {
		return Prepared{problem = "out of memory"}
	}
	d.loop_slot = slot
	return Prepared{data = d}
}

// compress_encodings copies the configured encodings, with the default order when empty.
@(private)
compress_encodings :: proc(d: ^Compress_Data, requested: []Encoding, env: ^Prepare_Env) -> string {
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

// compress_types parses the media type patterns, or the default list when none are given.
@(private)
compress_types :: proc(d: ^Compress_Data, requested: []string, env: ^Prepare_Env) -> string {
	source := requested
	list: []Compress_Type_Pattern
	if len(requested) == 0 {
		list = make([]Compress_Type_Pattern, len(COMPRESS_DEFAULT_TYPES), env.allocator)
		if list == nil && len(COMPRESS_DEFAULT_TYPES) > 0 {
			return "out of memory"
		}
		for text, i in COMPRESS_DEFAULT_TYPES {
			list[i] = compress_type_pattern(text)
		}
		d.types = list
		return ""
	}
	list = make([]Compress_Type_Pattern, len(source), env.allocator)
	if list == nil {
		return "out of memory"
	}
	for text, i in source {
		if problem := compress_type_check(text); len(problem) > 0 {
			return problem
		}
		buf, ok := saved_copy_slice(transmute([]u8)text, env.allocator)
		if !ok {
			return "out of memory"
		}
		list[i] = compress_type_pattern(string(buf))
	}
	d.types = list
	return ""
}

// compress_type_check refuses a media type pattern that can never match a type.
@(private)
compress_type_check :: proc(text: string) -> string {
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

// compress_type_pattern splits a checked media type into its prefix and suffix.
@(private)
compress_type_pattern :: proc(text: string) -> Compress_Type_Pattern {
	star := strings.index_byte(text, '*')
	if star < 0 {
		return Compress_Type_Pattern{prefix = text}
	}
	return Compress_Type_Pattern{prefix = text[:star], suffix = text[star + 1:], wildcard = true}
}

// compress_run puts the answer hook in place for every request, because Vary belongs to the type.
@(private)
compress_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	d := (^Compress_Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	_ = on_answer(c, compress_answer, d)
	return next(c)
}

// compress_answer compresses the final answer when its type, size, status and headers allow it.
@(private)
compress_answer :: proc(r: ^Request, res: ^Res, data: rawptr) {
	d := (^Compress_Data)(data)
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
	if !compress_type_allowed(d, content_type) {
		return
	}
	compress_add_vary(r, d)
	if len(body.data) < d.min_bytes {
		return
	}
	if has_resp_header(r, "Content-Encoding") {
		return
	}
	if compress_no_transform(r) {
		return
	}
	encoding, accepted := compress_pick_encoding(d, req_header(r, "Accept-Encoding"))
	if !accepted {
		return
	}
	loop := (^Compress_Loop)(loop_state(r, d.loop_slot))
	if loop == nil {
		return
	}
	packed, packed_ok := compress_pack(d, loop, encoding, body.data, r.arena)
	if !packed_ok || len(packed) >= len(body.data) {
		return
	}
	switch encoding {
	case .Zstd:
		_ = header_static(r, d.enc_zstd)
	case .Gzip:
		_ = header_static(r, d.enc_gzip)
	}
	compress_weaken_etag(r)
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

// compress_add_vary adds Accept-Encoding to Vary, using the prepared header when it is alone.
@(private)
compress_add_vary :: proc(r: ^Request, d: ^Compress_Data) {
	for &h in resp_headers(r) {
		if eq_ci_ascii(h.name, "Vary") {
			add_vary(r, "Accept-Encoding")
			return
		}
	}
	_ = header_static(r, d.vary)
}

// compress_no_transform tells if the request or the answer asks for no transformation.
@(private)
compress_no_transform :: proc(r: ^Request) -> bool {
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

// compress_weaken_etag turns a strong ETag of the answer into a weak one, as compression changes
// the bytes but not the representation.
@(private)
compress_weaken_etag :: proc(r: ^Request) {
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

// compress_type_allowed tells if a media type is one that gains by compression.
@(private)
compress_type_allowed :: proc(d: ^Compress_Data, content_type: string) -> bool {
	ct := compress_media_type(content_type)
	if len(ct) == 0 {
		return false
	}
	for pat in d.compressed {
		if compress_pattern_matches(pat, ct) {
			return false
		}
	}
	for pat in d.types {
		if compress_pattern_matches(pat, ct) {
			return true
		}
	}
	return false
}

// compress_media_type returns the bare media type, without parameters and surrounding space.
@(private)
compress_media_type :: proc(content_type: string) -> string {
	text := content_type
	for i in 0 ..< len(text) {
		if text[i] == ';' {
			text = text[:i]
			break
		}
	}
	return trim_ows(text)
}

// compress_pattern_matches matches a media type against a pattern, ignoring letter case.
@(private)
compress_pattern_matches :: proc(pat: Compress_Type_Pattern, text: string) -> bool {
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
