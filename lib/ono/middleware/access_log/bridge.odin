package access_log

import "onaz:ono/request"
import prep "onaz:ono/middleware/prepare"

Request :: request.Request
Res :: request.Res
Hook_Node :: request.Hook_Node
Prepare_Env :: prep.Prepare_Env
Prepared :: prep.Prepared
Loop_Part :: prep.Loop_Part
prepared_new :: prep.prepared_new
loop_part_add :: prep.loop_part_add
hook_link :: request.hook_link
loop_state :: request.loop_state
client_address :: request.client_address
full_path :: request.full_path
req_header :: request.req_header
route_pattern :: request.route_pattern
