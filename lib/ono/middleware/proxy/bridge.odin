package proxy

import "onaz:ono/request"
import prep "onaz:ono/middleware/prepare"

Request :: request.Request

// Internal: decides for one request whether the proxy passes it to the next handler.
Skip :: request.Skip
Header_Pair :: request.Header_Pair
Resp_Header :: request.Resp_Header
Prepare_Env :: prep.Prepare_Env
Prepared :: prep.Prepared
Loop_Part :: prep.Loop_Part
prepared_new :: prep.prepared_new
loop_part_add :: prep.loop_part_add
clone_text :: prep.clone_text
clone_texts :: prep.clone_texts
eq_ci_ascii :: request.eq_ci_ascii
trim_ows :: request.trim_ows
header_token_char :: request.header_token_char
hex_nibble :: request.hex_nibble
resp_header_append :: request.resp_header_append
resp_headers_reserve :: request.resp_headers_reserve
is_trusted :: request.is_trusted
