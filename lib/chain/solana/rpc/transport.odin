package sol_rpc

import "onaz:net/jsonrpc"

// Transport is the tagged union of JSON-RPC transports from net/jsonrpc.
// Mock_Transport is for offline tests; Custom_Transport embeds the client in
// another runtime; Http_Transport and Ws_Transport cover live endpoints.
Transport :: jsonrpc.Transport

Http_State :: jsonrpc.Http_State
Http_Transport :: jsonrpc.Http_Transport
http_transport_init :: jsonrpc.http_transport_init
http_transport_destroy :: jsonrpc.http_transport_destroy
Mock_Entry :: jsonrpc.Mock_Entry
Mock_Transport :: jsonrpc.Mock_Transport
Custom_Transport :: jsonrpc.Custom_Transport
transport_destroy :: jsonrpc.transport_destroy

// transport_send sends one serialized JSON-RPC request and returns owned
// response bytes, mapping generic errors to this package's Error.
@(require_results)
transport_send :: proc(t: Transport, request_bytes: []u8, allocator := context.allocator) -> ([]u8, Error) {
	body, err := jsonrpc.transport_send(t, request_bytes, allocator)
	return body, generic_error(err)
}
