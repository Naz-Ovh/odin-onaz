package jsonrpc

// Opaque_Error lets an adapter preserve a caller-specific error code.
Opaque_Error :: struct { code: int }

Error :: union {
	Transport_Error,
	Rpc_Error,
	Decode_Error,
	Opaque_Error,
}

Transport_Error :: enum {
	None,
	Not_Configured,
	Not_Found,
	Custom_Failed,
	Http_Failed,
	Http_Status,
	Response_Too_Large,
	Unsupported_Transport,
	Mock_Response_Invalid,
	Ws_Failed,
	Subscription_Queue_Full,
	Subscription_Not_Found,
}

// DEFAULT_MAX_RESPONSE_BYTES caps transport responses (4 MiB) unless the
// client's max_response_bytes field is set to a positive value.
DEFAULT_MAX_RESPONSE_BYTES :: 4 * 1024 * 1024

Decode_Error :: enum {
	None,
	Invalid_Json,
	Invalid_Envelope,
	Missing_Result,
	Missing_Error,
	Invalid_Id,
	Overflow,
	Missing_Field,
	Wrong_Type,
	Allocation_Failed,
}

// Rpc_Error is a JSON-RPC error object. message and data are allocated with
// the allocator passed to the parser/client call; call error_destroy when
// finished with an Error that may hold one.
Rpc_Error :: struct {
	code:    i64,
	message: string,
	data:    string,
}

// error_destroy releases any strings owned by e and clears it to nil.
error_destroy :: proc(e: ^Error, allocator := context.allocator) {
	if e == nil {
		return
	}
	if rerr, ok := e^.(Rpc_Error); ok {
		if len(rerr.message) > 0 {
			delete(rerr.message, allocator)
		}
		if len(rerr.data) > 0 {
			delete(rerr.data, allocator)
		}
	}
	e^ = nil
}

Response :: Rpc_Response

// Rpc_Response is one parsed JSON-RPC 2.0 response envelope. result holds
// the exact raw JSON text of the result member (owned by the caller), or
// error holds the parsed error object. Use rpc_response_destroy.
Rpc_Response :: struct {
	id:     Maybe(u64),
	result: string,
	error:  Maybe(Rpc_Error),
}

// rpc_response_destroy releases the owned strings in r and zeroes it.
rpc_response_destroy :: proc(r: ^Rpc_Response, allocator := context.allocator) {
	if r == nil {
		return
	}
	if len(r.result) > 0 {
		delete(r.result, allocator)
	}
	if rerr, ok := r.error.?; ok {
		if len(rerr.message) > 0 {
			delete(rerr.message, allocator)
		}
		if len(rerr.data) > 0 {
			delete(rerr.data, allocator)
		}
	}
	r^ = {}
}

