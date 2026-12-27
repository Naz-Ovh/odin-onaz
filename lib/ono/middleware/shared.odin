package middleware

import "onaz:ono/request"
import prep "onaz:ono/middleware/prepare"

Prepare_Env :: prep.Prepare_Env
Prepared :: prep.Prepared
prepared_new :: prep.prepared_new
clone_text :: prep.clone_text
clone_texts :: prep.clone_texts
loop_part_add :: prep.loop_part_add
Loop_Part :: prep.Loop_Part
Hook_Node :: request.Hook_Node
Resp_Header :: request.Resp_Header
static_header :: request.static_header
hook_link :: request.hook_link
hook_add_answer :: request.hook_add_answer
on_answer :: request.on_answer
on_finish :: request.on_finish
set_value :: request.set_value
header :: request.header
header_static :: request.header_static
header_static_list :: request.header_static_list
has_resp_header :: request.has_resp_header
resp_header_append :: request.resp_header_append
resp_headers :: request.resp_headers
add_vary :: request.add_vary
req_header :: request.req_header
cookie :: request.cookie
loop_state :: request.loop_state
Body :: request.Body
eq_ci_ascii :: request.eq_ci_ascii
trim_ows :: request.trim_ows
Http_Error :: request.Http_Error
hex_nibble :: request.hex_nibble
query_raw :: request.query_raw
Later :: request.Later
Cookie :: request.Cookie
set_cookie :: request.set_cookie
url_decode :: request.url_decode
MAX_PARAMS :: request.MAX_PARAMS
ip_parse :: request.ip_parse
ip_bytes :: request.ip_bytes
trusted_parse :: request.trusted_parse
client_address :: request.client_address

Request :: request.Request
Res :: request.Res

// Skip decides for one request whether a middleware does nothing. True passes the request on.
Skip :: request.Skip
