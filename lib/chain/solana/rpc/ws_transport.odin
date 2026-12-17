package sol_rpc

import "base:runtime"
import "onaz:net/jsonrpc"

// Ws_Frame_Source is the callback frame source accepted by
// ws_transport_init_frames. Errors use this package's Error type.
Ws_Frame_Source :: struct {
	user:      rawptr,
	send_text: proc(user: rawptr, text: string) -> Error,
	recv_text: proc(user: rawptr, allocator: runtime.Allocator) -> ([]u8, Error),
}

Ws_Transport_Options :: jsonrpc.Ws_Transport_Options
WS_TRANSPORT_DEFAULT :: jsonrpc.WS_TRANSPORT_DEFAULT
Ws_Transport :: jsonrpc.Ws_Transport
Ws_State :: jsonrpc.Ws_State
ws_transport_destroy :: jsonrpc.ws_transport_destroy

// ws_transport_init creates a WebSocket transport for a ws:// or wss:// URL.
// Solana notifications use different methods per subscription, so the generic
// transport accepts any subscription method name.
ws_transport_init :: proc(url: string, options := WS_TRANSPORT_DEFAULT, allocator := context.allocator) -> Ws_Transport {
	return jsonrpc.ws_transport_init(url, options, allocator)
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

// ws_transport_init_frames creates a WebSocket transport backed by an
// in-memory or custom frame source.
ws_transport_init_frames :: proc(
	source: Ws_Frame_Source,
	options := WS_TRANSPORT_DEFAULT,
	allocator := context.allocator,
) -> Ws_Transport {
	adapter := new(Ws_Frame_Source, allocator)
	if adapter == nil {
		return {}
	}
	adapter^ = source
	io := jsonrpc.Ws_Frame_Source{
		user      = adapter,
		send_text = frame_send_adapter,
		recv_text = frame_recv_adapter,
	}
	t := jsonrpc.ws_transport_init_frames(io, options, allocator)
	if t.state == nil {
		free(adapter, allocator)
		return {}
	}
	t.state.raw_subscription_ids = true
	t.state.io_destroy = frame_destroy_adapter
	return t
}
