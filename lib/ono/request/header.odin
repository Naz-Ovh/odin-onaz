package request

import "base:runtime"
import server "onaz:net/http/server"

// Static_Header is a response header checked once at startup, sent as one prepared line.
// Build one with static_header. The zero value is empty and header_static refuses it.
// See: static_header, header_static, header_static_list
Static_Header :: server.Prepared_Header

// static_header checks name and value and prepares them in allocator as one header line.
// Fails: false on a bad name or value (a line break), or when allocator has no memory.
// Memory: the result owns allocator memory and stays valid until the caller frees it.
// Use: h, ok := ono.static_header("X-One", "1", app.allocator)
// See: Static_Header, header_static
@(require_results)
static_header :: proc(name, value: string, allocator: runtime.Allocator) -> (Static_Header, bool) {
	return server.prepared_header_make(name, value, allocator)
}
