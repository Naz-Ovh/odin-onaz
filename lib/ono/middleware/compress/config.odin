package ono_compress

import "onaz:ono/request"
import prep "onaz:ono/middleware/prepare"

// Skip decides for one request whether a middleware does nothing. True passes the request on.
Skip :: request.Skip

// Encoding is one content coding the compression middleware can send.
Encoding :: enum u8 {
	Zstd,
	Gzip,
}

// Config configures compression. The zero value compresses by body type from 256 bytes,
// zstd preferred over gzip, negotiated by Accept-Encoding. See compress.Config in the README table.
// Fails: a level outside 0 to 10, a negative min_bytes, a repeated or unknown encoding, or a bad
// type pattern becomes an app_error at start.
Config :: struct {
	skip:      Skip, // Passes the request on uncompressed when true. Nil never skips.
	encodings: []Encoding, // Server preference order. Empty = Zstd, then Gzip.
	level:     int, // Compression level 1 to 10. 0 = zstd 3 for zstd and the gzip default for gzip.
	min_bytes: int, // Smallest body to compress, in bytes. 0 = 256.
	types:     []string, // Media types to compress, with an optional *: "text/*", "application/*+json". Empty = the default text list.
}

eq_ci_ascii :: request.eq_ci_ascii
trim_ows :: request.trim_ows

Request :: request.Request
Res :: request.Res
Body :: request.Body
Prepare_Env :: prep.Prepare_Env
Prepared :: prep.Prepared
Loop_Part :: prep.Loop_Part
prepared_new :: prep.prepared_new
loop_part_add :: prep.loop_part_add
saved_copy_slice :: request.saved_copy_slice
mw_resp_header :: request.mw_resp_header
loop_state :: request.loop_state
on_answer :: request.on_answer
req_header :: request.req_header
header :: request.header
header_static :: request.header_static
has_resp_header :: request.has_resp_header
resp_headers :: request.resp_headers
add_vary :: request.add_vary
header_list_contains :: request.header_list_contains
static_header :: request.static_header
header_token_char :: request.header_token_char
