package evm_rpc

import "base:runtime"
import "onaz:net/jsonrpc"

// Ws_Frame_Source adapts existing EVM callbacks to the generic transport.
Ws_Frame_Source :: struct {
	user: rawptr,
	send_text: proc(user: rawptr, text: string) -> Error,
	recv_text: proc(user: rawptr, allocator: runtime.Allocator) -> ([]u8, Error),
}
Ws_Transport_Options :: jsonrpc.Ws_Transport_Options
WS_TRANSPORT_DEFAULT :: jsonrpc.WS_TRANSPORT_DEFAULT
Ws_Transport :: jsonrpc.Ws_Transport
Ws_State :: jsonrpc.Ws_State
ws_transport_destroy :: jsonrpc.ws_transport_destroy

@(private, require_results)
to_generic_error :: proc(err: Error) -> jsonrpc.Error {
	switch e in err {
	case nil: return nil
	case Transport_Error: return e
	case Rpc_Error: return e
	case Decode_Error:
		switch e {
		case .None: return jsonrpc.Decode_Error.None
		case .Invalid_Json: return jsonrpc.Decode_Error.Invalid_Json
		case .Invalid_Envelope: return jsonrpc.Decode_Error.Invalid_Envelope
		case .Missing_Result: return jsonrpc.Decode_Error.Missing_Result
		case .Missing_Error: return jsonrpc.Decode_Error.Missing_Error
		case .Invalid_Id: return jsonrpc.Decode_Error.Invalid_Id
		case .Overflow: return jsonrpc.Decode_Error.Overflow
		case .Missing_Field: return jsonrpc.Decode_Error.Missing_Field
		case .Wrong_Type: return jsonrpc.Decode_Error.Wrong_Type
		case .Invalid_Quantity, .Invalid_Hex, .Invalid_Address, .Invalid_Hash: return jsonrpc.Opaque_Error{code = int(e)}
		case .Allocation_Failed: return jsonrpc.Decode_Error.Allocation_Failed
		}
	}
	return nil
}

@(private)
frame_send_adapter :: proc(user: rawptr, text: string) -> jsonrpc.Error {
	source := (^Ws_Frame_Source)(user)
	if source.send_text == nil {
		return Transport_Error.Not_Configured
	}
	return to_generic_error(source.send_text(source.user, text))
}

@(private)
frame_recv_adapter :: proc(user: rawptr, allocator: runtime.Allocator) -> ([]u8, jsonrpc.Error) {
	source := (^Ws_Frame_Source)(user)
	if source.recv_text == nil {
		return nil, Transport_Error.Not_Configured
	}
	frame, err := source.recv_text(source.user, allocator)
	return frame, to_generic_error(err)
}

@(private)
frame_destroy_adapter :: proc(user: rawptr, allocator: runtime.Allocator) {
	free(user, allocator)
}

@(require_results)
ws_transport_init :: proc(url: string, options := WS_TRANSPORT_DEFAULT, allocator := context.allocator) -> Ws_Transport {
	t := jsonrpc.ws_transport_init(url, options, allocator)
	if t.state != nil {
		t.state.notification_method = "eth_subscription"
		t.state.raw_subscription_ids = false
	}
	return t
}

@(require_results)
ws_transport_init_frames :: proc(source: Ws_Frame_Source, options := WS_TRANSPORT_DEFAULT, allocator := context.allocator) -> Ws_Transport {
	adapter := new(Ws_Frame_Source, allocator)
	if adapter == nil {
		return {}
	}
	adapter^ = source
	io := jsonrpc.Ws_Frame_Source{user = adapter, send_text = frame_send_adapter, recv_text = frame_recv_adapter}
	t := jsonrpc.ws_transport_init_frames(io, options, allocator)
	if t.state == nil {
		free(adapter, allocator)
		return {}
	}
	t.state.notification_method = "eth_subscription"
	t.state.raw_subscription_ids = false
	t.state.io_destroy = frame_destroy_adapter
	return t
}

@(private, require_results)
ws_transport_send :: proc(t: Ws_Transport, request: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	body, err := jsonrpc.ws_transport_send(t, request, allocator)
	return body, generic_error(err)
}
