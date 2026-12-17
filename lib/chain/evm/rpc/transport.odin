package evm_rpc

import "base:runtime"
import "onaz:net/jsonrpc"

// Transport is the tagged union of JSON-RPC transports. It has no vtables
// and holds no global state. Custom_Transport is the escape hatch for WASM
// fetch or an EIP-1193 bridge; Mock_Transport is for offline tests.
Transport :: union {
	Http_Transport,
	Mock_Transport,
	Custom_Transport,
	Ws_Transport,
}

Http_State :: jsonrpc.Http_State
Http_Transport :: jsonrpc.Http_Transport
http_transport_init :: jsonrpc.http_transport_init
http_transport_destroy :: jsonrpc.http_transport_destroy
Mock_Entry :: jsonrpc.Mock_Entry
Mock_Transport :: jsonrpc.Mock_Transport

// transport_destroy releases transport-owned resources (only Http_Transport
// currently owns any). Mock and Custom transports borrow their tables and
// callbacks.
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
		// borrowed callback/user
	case Ws_Transport:
		ws_transport_destroy(&v)
	}
}

// Custom_Transport forwards request bytes to send(user, request, allocator).
// The callback returns an owned response byte slice, released by the client.
Custom_Transport :: struct {
	user: rawptr,
	send: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, Error),
}

// transport_send sends one serialized JSON-RPC request (single or batch)
// through the chosen transport and returns the owned response bytes.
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
		return custom_transport_send(v, request_bytes, allocator)
	case Ws_Transport:
		return ws_transport_send(v, request_bytes, allocator)
	}
	return nil, Transport_Error.Unsupported_Transport
}

@(private, require_results)
custom_transport_send :: proc(t: Custom_Transport, request_bytes: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	if t.send == nil {
		return nil, Transport_Error.Not_Configured
	}
	return t.send(t.user, request_bytes, allocator)
}
