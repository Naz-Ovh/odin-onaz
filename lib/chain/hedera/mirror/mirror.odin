// Read-only client for the Hedera Mirror Node REST API (`/api/v1/...`)
// over onaz:net/http, with types from onaz:chain/hedera/core. Field
// names follow the hiero-mirror-node OpenAPI spec
// (rest/api/v1/openapi.yml, Apache-2.0): accounts, balances,
// transactions, the network endpoints, and POST /contracts/call.
// Implemented in the same transport-mirroring idiom as
// chain/evm/rpc: a tagged Transport union (Http over a keep-alive
// pool, an offline Mock table, or a Custom callback), strict
// onaz:encoding/njson decoders, and one high-level proc per endpoint
// plus the low-level builders, parsers and page decoders they use.
package mirror

// Base URLs of the public mirror nodes. Use any of them (or a custom
// base) with http_client_init or http_transport_init.
MAINNET_BASE_URL :: "https://mainnet.mirrornode.hedera.com"
TESTNET_BASE_URL :: "https://testnet.mirrornode.hedera.com"
PREVIEWNET_BASE_URL :: "https://previewnet.mirrornode.hedera.com"

// DEFAULT_MAX_RESPONSE_BYTES caps one transport response (4 MiB)
// unless the client's max_response_bytes field is set positive.
DEFAULT_MAX_RESPONSE_BYTES :: 4 * 1024 * 1024

// DEFAULT_MAX_PAGES bounds paginated *_all calls when the caller
// passes max_pages 0.
DEFAULT_MAX_PAGES :: 10

// Error is the single error type returned by this package. A
// Transport_Error means no usable response was produced, a
// Mirror_Error is the mirror node's `_status.messages` error object
// (with the HTTP status; owned strings, released by error_destroy),
// and a Decode_Error marks malformed or unexpected payloads, bad
// query inputs, or a paging bound being exceeded.
Error :: union {
	Transport_Error,
	Mirror_Error,
	Decode_Error,
}

Transport_Error :: enum {
	None,
	Not_Configured,
	Not_Found,
	Http_Failed,
	Response_Too_Large,
	Unsupported_Transport,
	Mock_Response_Invalid,
	Custom_Failed,
}

Decode_Error :: enum {
	None,
	Invalid_Json,
	Invalid_Query,
	Invalid_Timestamp,
	Invalid_Transaction_Id,
	Invalid_Account_Id,
	Invalid_Account_Ref,
	Invalid_Address,
	Invalid_Hex,
	Invalid_Amount,
	Missing_Field,
	Wrong_Type,
	Overflow,
	Too_Many_Pages,
	Allocation_Failed,
}

// Mirror_Message is one entry of the mirror `_status.messages` array.
Mirror_Message :: struct {
	message: string,
	detail:  string,
	data:    string,
}

// Mirror_Error is a non-2xx mirror response. status is the HTTP
// status; messages are owned (at least one entry, a generated
// "http status ..." fallback when the body carried no _status).
Mirror_Error :: struct {
	status:   u16,
	messages: []Mirror_Message,
}

// error_destroy releases any strings owned by e and clears it to nil.
error_destroy :: proc(e: ^Error, allocator := context.allocator) {
	if e == nil {
		return
	}
	if merr, ok := e^.(Mirror_Error); ok {
		for i in 0 ..< len(merr.messages) {
			msg := &merr.messages[i]
			if len(msg.message) > 0 {
				delete(msg.message, allocator)
			}
			if len(msg.detail) > 0 {
				delete(msg.detail, allocator)
			}
			if len(msg.data) > 0 {
				delete(msg.data, allocator)
			}
		}
		if len(merr.messages) > 0 {
			delete(merr.messages, allocator)
		}
	}
	e^ = nil
}

// Order is the mirror `order` query value. Default omits the
// parameter and keeps the endpoint's own default order.
Order :: enum {
	Default,
	Asc,
	Desc,
}

// order_query_value renders an Order as "asc"/"desc" ("" for Default).
order_query_value :: proc(order: Order) -> string {
	switch order {
	case .Default:
		return ""
	case .Asc:
		return "asc"
	case .Desc:
		return "desc"
	}
	return ""
}

// Transaction_Result_Filter is the mirror `result` query value:
// success/fail, or Any to omit the parameter.
Transaction_Result_Filter :: enum {
	Any,
	Success,
	Fail,
}

// Balance_Type_Filter is the mirror `type` query value on
// /transactions: credit/debit, or Any to omit the parameter.
Balance_Type_Filter :: enum {
	Any,
	Credit,
	Debit,
}
