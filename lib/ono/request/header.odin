package request

import "base:runtime"
import server "onaz:net/http/server"

// Static_Header is a response header checked at startup.
Static_Header :: server.Prepared_Header

// static_header checks and prepares a fixed response header.
@(require_results)
static_header :: proc(name, value: string, allocator: runtime.Allocator) -> (Static_Header, bool) {
	return server.prepared_header_make(name, value, allocator)
}
