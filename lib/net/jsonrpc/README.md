# onaz:net/jsonrpc

Chain-independent JSON-RPC 2.0 request building, response parsing, transport
and subscription handling. Envelope parsing and request writing run on
`onaz:encoding/njson` (zero-DOM `Cursor` scanning and SIMD string escaping).
Import `onaz:net/jsonrpc` with
`-collection:onaz=.`. `chain/evm/rpc` provides Ethereum-specific methods,
value writers and decoders while preserving its original API.

## High-level API

`client_init` takes ownership of an HTTP, WebSocket, mock or custom transport;
release it with `client_destroy`. `call` accepts a method and a raw JSON array
of parameters and returns owned raw JSON result text. `call_batch` accepts a
built batch and returns responses validated against its unique numeric request
IDs; use `batch_response_find` and `batch_responses_destroy`. Returned errors
may contain allocated RPC error data; release them with `error_destroy`.
Clients are synchronous and must not be used concurrently.

```odin
entries := []jsonrpc.Mock_Entry{
	{method = "ping", response = `{"jsonrpc":"2.0","id":0,"result":"pong"}`},
}
c := jsonrpc.client_init(jsonrpc.Mock_Transport{entries = entries})
defer jsonrpc.client_destroy(&c)
result, err := jsonrpc.call(&c, "ping", "[]")
defer if err == nil {
	delete(result)
	// result is `"pong"`
} else {
	jsonrpc.error_destroy(&err)
}
```

`subscribe` takes a method and JSON-array parameters and returns an owned,
canonical JSON subscription ID: `"name"` for a string ID or `123` for an
unsigned integer ID. Pass this ID unchanged to `notification_next` and
`unsubscribe`, and delete it when finished. `unsubscribe` also takes the
chain's unsubscribe method name. The queue is bounded and notifications
encountered while awaiting a response are retained. The transport's
`notification_method` field can restrict accepted notification methods.
The built-in notification parser expects an object with `params.subscription`
and `params.result`. WebSocket calls read synchronously; callers should set
suitable socket timeouts. The default response cap is 4 MiB.

## Low-level API

Use `request_begin`, `param_*`, `request_end`, `batch_begin` and `batch_end`
to build JSON in a `strings.Builder`. `write_object_key` opens a member of
an object. `param_raw` takes already valid JSON. `transport_send` sends the
encoded bytes, and `parse_response` or `parse_batch_responses` parses the
owned response. `json_string_escaped_len(s, style)` returns the escaped
string body length and `json_string_escape(dst, s, style)` writes it;
`Json_Escape_Style` selects `Short_Controls` or `Unicode_Controls`. `parse_single_result` checks a response ID and extracts the
result. `Response` aliases `Rpc_Response`; `Rpc_Error`, `Error`, and the
transport and decode error enums describe failures.

`parse_subscription_notification_raw`, queue operations, WebSocket frame
sources and the HTTP/mock/custom/WebSocket transports are available for
callers composing their own path. The generic client emits numeric request
IDs and accepts unsigned numeric response IDs. Raw results and parsed
responses belong to the allocator supplied to the operation.

## One-pass response reader

`Response_Reader` walks one response envelope over a borrowed reply without
copying the result. `response_open` stops the shared `njson.Cursor` at the
result value; decode that value, record its end with `response_result_done`,
then call `response_close` to validate the rest of the envelope and expected
ID. `response_result_length` returns the raw result byte count. Owned RPC
errors are released with `error_destroy`.

```odin
read_result_length :: proc(reply: string) -> (int, jsonrpc.Error) {
	r, err := jsonrpc.response_open(reply, 1)
	if err != nil {
		return 0, err
	}
	cursor := r.cursor
	if njson.cursor_skip(&cursor).code != .None {
		return 0, jsonrpc.Decode_Error.Invalid_Json
	}
	jsonrpc.response_result_done(&r, cursor)
	if err = jsonrpc.response_close(&r); err != nil {
		return 0, err
	}
	return jsonrpc.response_result_length(&r), nil
}
```

## Platforms

Native targets get the socket HTTP transport (`net/http` pool) and the
socket WebSocket transport (`net/ws`, lazily dialed). On `js_wasm32`
there are no raw sockets, so those two initializers are inert and their
sends return `Transport_Error.Unsupported_Transport` (a zero transport
that was never initialized returns `Not_Configured` instead). Mock,
custom and WebSocket frame-source (`ws_transport_init_frames`)
transports are portable and fully functional on JS; `just check-wasm`
type-checks this package and the EVM packages built on it.

| File | Purpose |
| --- | --- |
| `client.odin` | Client, calls, response limit and batch ID validation |
| `json_write.odin` | JSON request and batch writers with SIMD string escaping |
| `request_writer.odin` | `Request_Writer`: checked room once, then direct writes into the request buffer |
| `json_parse.odin`, `reader.odin`, `types.odin` | njson-backed envelope scanning, one-pass response reader and errors |
| `transport.odin`, `ws_transport.odin` | Portable mock/custom transports and WebSocket frame-source core |
| `transport_http.odin`, `ws_socket.odin` | Native socket HTTP and WebSocket transports (`!js`) |
| `transport_http_js.odin`, `ws_socket_js.odin` | Inert JS stubs for the socket transports (`js`) |
| `subscription.odin` | Notification parsing, bounded queue and subscription calls |
| `*_test.odin` | Builders, envelopes, calls, batches, cap and subscriptions |
| `example/main.odin` | Mock call and batch |

The JSON-RPC 2.0 specification's [batch and response rules](https://www.jsonrpc.org/specification)
informed ID matching and the envelope tests. [Alloy](https://github.com/alloy-rs/alloy)
(MIT or Apache-2.0) was consulted for its transport, RPC client and pubsub
separation. The test suite includes the specification’s positional `subtract` example; no upstream source code was copied.
