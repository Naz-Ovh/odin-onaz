package sui_rpc

import "base:runtime"
import "onaz:net/jsonrpc"

// Transport is the tagged union of JSON-RPC transports. It has no vtables
// and no global state. Mock_Transport is for offline tests; Http_Transport
// talks to a live full node; Custom_Transport is the escape hatch for an
// embedding bridge.
Transport :: union {
	Http_Transport,
	Mock_Transport,
	Custom_Transport,
}

Http_State :: jsonrpc.Http_State
Http_Transport :: jsonrpc.Http_Transport
http_transport_init :: jsonrpc.http_transport_init
http_transport_destroy :: jsonrpc.http_transport_destroy
Mock_Entry :: jsonrpc.Mock_Entry
Mock_Transport :: jsonrpc.Mock_Transport

// Custom_Transport forwards request bytes to send(user, request, allocator).
// The callback returns an owned response byte slice, released by the client.
Custom_Transport :: struct {
	user: rawptr,
	send: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, Error),
}

// transport_destroy releases transport-owned resources. Mock and Custom
// transports borrow their tables and callbacks.
transport_destroy :: proc(t: ^Transport, allocator := context.allocator) {
	if t == nil {
		return
	}
	switch &v in t^ {
	case Http_Transport:
		http_transport_destroy(&v, allocator)
	case Mock_Transport:
		// borrowed entries
	case Custom_Transport:
		// borrowed callback and user pointer
	}
}

// transport_send sends one serialized JSON-RPC request (single or batch)
// and returns the owned response bytes.
@(require_results)
transport_send :: proc(t: Transport, request_bytes: []u8, allocator := context.allocator) -> ([]u8, Error) {
	switch v in t {
	case Http_Transport:
		body, err := jsonrpc.http_transport_send(v, request_bytes, allocator)
		return body, generic_error(err)
	case Mock_Transport:
		body, err := jsonrpc.mock_transport_send(v, request_bytes, allocator)
		return body, generic_error(err)
	case Custom_Transport:
		if v.send == nil {
			return nil, Transport_Error.Not_Configured
		}
		return v.send(v.user, request_bytes, allocator)
	}
	return nil, Transport_Error.Unsupported_Transport
}
