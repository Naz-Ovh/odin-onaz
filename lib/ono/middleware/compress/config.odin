package ono_compress

import "onaz:ono/request"
import prep "onaz:ono/middleware/prepare"

Skip :: request.Skip

Encoding :: enum u8 {
	Zstd,
	Gzip,
}

Config :: struct {
	skip:      Skip,
	encodings: []Encoding,
	level:     int,
	min_bytes: int,
	types:     []string,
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
