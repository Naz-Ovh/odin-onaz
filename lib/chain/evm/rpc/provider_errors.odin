package evm_rpc

// Provider_Error_Kind classifies EIP-1193 provider error codes. Unknown keeps
// the original code and message so callers can inspect vendor-specific errors.
Provider_Error_Kind :: enum u8 {
	Unknown,
	User_Rejected,
	Unauthorized,
	Unsupported_Method,
	Disconnected,
	Chain_Disconnected,
	Unrecognized_Chain,
	Internal,
}

// Provider_Error is a borrowed view of an Rpc_Error from a provider. message
// and data remain owned by the source Error and are valid only while it is.
Provider_Error :: struct {
	kind:    Provider_Error_Kind,
	code:    i64,
	message: string,
	data:    string,
}

@(private, require_results)
provider_error_kind_for_code :: proc(code: i64) -> Provider_Error_Kind {
	switch code {
	case 4001:
		return .User_Rejected
	case 4100:
		return .Unauthorized
	case 4200:
		return .Unsupported_Method
	case 4900:
		return .Disconnected
	case 4901:
		return .Chain_Disconnected
	case 4902:
		return .Unrecognized_Chain
	case -32603:
		return .Internal
	case:
		return .Unknown
	}
}

// provider_error_parse extracts a structured provider error from an RPC error.
// It allocates nothing; message and data are borrowed from err. It returns
// false for nil and for transport/decode errors, which carry no provider code.
@(require_results)
provider_error_parse :: proc(err: Error) -> (Provider_Error, bool) {
	switch e in err {
	case Rpc_Error:
		return Provider_Error{
			kind    = provider_error_kind_for_code(e.code),
			code    = e.code,
			message = e.message,
			data    = e.data,
		}, true
	case nil, Transport_Error, Decode_Error:
		return {}, false
	}
	return {}, false
}
