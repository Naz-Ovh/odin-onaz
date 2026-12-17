# onaz:net/mcp

Pure-Odin Model Context Protocol (MCP `2025-03-26`) client and server in
`package mcp`. It combines a sans-I/O JSON-RPC 2.0 / capability core parsed
with zero-DOM `onaz:encoding/njson` `Cursor` scanning, newline-delimited
`stdio` framing, and a blocking Streamable HTTP client over `onaz:net/http`
and `onaz:net/sse`.

Import it as `import "onaz:net/mcp"` with `-collection:onaz=<repo>/lib`.

## Server core

`Server` is valid zero-initialized. `server_init` optionally selects an
allocator, and `server_destroy` releases the flat `Tool_Def`, `Resource_Def`
and `Prompt_Def` slices plus the reusable result scratch buffer. Definitions
borrow their strings for the server lifetime.

```odin
import "core:fmt"
import "onaz:net/mcp"

echo_tool :: proc(user_data: rawptr, args_json: []u8, out: ^[dynamic]u8) -> mcp.Error {
	_ = user_data
	_ = args_json
	return mcp.write_tool_text_result(out, "echo:ok", false)
}

main :: proc() {
	srv: mcp.Server
	mcp.server_init(&srv)
	defer mcp.server_destroy(&srv)
	_ = mcp.server_add_tool(&srv, mcp.Tool_Def{
		name = "echo",
		description = "echo tool",
		input_schema_json = `{"type":"object","properties":{"text":{"type":"string"}}}`,
		handler = echo_tool,
	})

	out: [dynamic]u8
	defer delete(out)
	request := transmute([]u8)string(
		`{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hi"}}}`,
	)
	has_reply, err := mcp.server_handle_line(&srv, request, &out)
	_ = err
	if has_reply {
		fmt.println(string(out[:]))
	}
}
```

- `server_add_tool`, `server_add_resource` and `server_add_prompt` validate
  names, handlers and duplicate targets. An empty tool schema defaults to
  `{"type":"object"}`; schemas must be compact JSON objects.
- `server_handle_line(srv, req_json, out)` parses one request or notification
  and appends one compact single-line JSON reply to `out` when `has_reply` is
  true. It does not append a newline. Notifications such as
  `notifications/initialized` and `notifications/progress` return
  `(false, .None)`.
- Successful dispatches cover `initialize`, `ping`, `tools/list`,
  `tools/call`, `resources/list`, `resources/read`, `prompts/list` and
  `prompts/get`. Errors use standard codes `-32700`, `-32600`, `-32601`,
  `-32602` and `-32603`; malformed input still writes its JSON-RPC error
  reply and returns the mapped `Error` with `has_reply = true`.
- Handlers write the raw JSON `result` value into `out`.
  `write_tool_text_result`, `write_resource_text_result` and
  `write_prompt_text_result` produce the common MCP text result shapes.
  Handlers return `.None` on success or an `Error` to produce a JSON-RPC
  error reply.
- `server_handle_line` is transport-independent: call it from a stdio loop,
  an HTTP POST handler, or in-memory tests.

## stdio framing

`Stdio_Framer` is a valid zero-init incremental splitter for newline-delimited
JSON-RPC on `stdin`/`stdout`. It splits strictly on `\n`; `\r` is line data.
`framer_feed` accepts arbitrary chunk boundaries and `framer_next_line`
borrows a complete line without its terminator. `DEFAULT_MAX_LINE_BYTES`
(4 MiB) bounds an unterminated line unless `framer_init` sets
`max_line_bytes`.

`write_framed_line(out, json_line)` appends one line plus `\n` and rejects
embedded `\n` or `\r` bytes so a reply cannot inject another frame.

```odin
f: mcp.Stdio_Framer
mcp.framer_init(&f)
defer mcp.framer_destroy(&f)

_ = mcp.framer_feed(&f, chunk)
line: []u8
for {
	ok, err := mcp.framer_next_line(&f, &line)
	if !ok {
		_ = err
		break
	}
	// line is borrowed until the next framer_feed call.
}
```

## Streamable HTTP client

`Http_Client` is a synchronous Streamable HTTP MCP client. Create one with
`http_client_init(url, options, allocator)` and release it with
`http_client_destroy`. `Http_Client_Options` carries an optional starting
`session_id`, `http_options` (custom headers, timeout, TLS roots, proxy,
pool, body caps and so on) and `client_name`/`client_version` strings.

Every request sends `POST` with `Accept: application/json,
text/event-stream` and `Content-Type: application/json`, merges user headers
without duplicating client-managed `Accept`, `Content-Type` or
`Mcp-Session-Id`, automatically sends the current `Mcp-Session-Id`, and
updates it from each response. Responses are accepted as both immediate
`application/json` bodies and `text/event-stream` streams parsed with
`onaz:net/sse`; SSE progress notifications before the matching response are
ignored.

```odin
import "onaz:net/mcp"

c, cerr := mcp.http_client_init("http://127.0.0.1:8080/mcp")
if cerr != .None {
	return
}
defer mcp.http_client_destroy(&c)

init_result, ierr := mcp.http_initialize(&c)
if ierr != .None {
	return
}
defer delete(init_result)

tools_result, terr := mcp.http_list_tools(&c)
if terr != .None {
	return
}
defer delete(tools_result)
```

- `http_initialize` performs the `initialize` request and then sends the
  `notifications/initialized` notification, returning the raw initialize
  result JSON.
- `http_list_tools`, `http_call_tool`, `http_list_resources`,
  `http_read_resource`, `http_list_prompts`, `http_get_prompt`, `http_ping`
  and `http_call_raw` map to their MCP methods. `http_call_tool` and
  `http_get_prompt` accept a raw JSON object for `arguments` (default `"{}"`).
- `http_notify` sends any raw JSON-RPC notification (no id) and accepts any
  2xx reply. `http_call_raw` accepts any method and optional raw JSON
  `params`; an empty string omits `params`.
- All result-returning calls give a raw JSON result `string` owned by the
  supplied allocator (default `context.allocator`; release with `delete`).
- On JSON-RPC error responses the call returns `.Rpc_Error` and records
  `client.rpc_error_code` and `client.rpc_error_message` (owned by the client
  and cleared by `http_client_destroy`). `client.last_http_status` holds the
  most recent HTTP status; non-2xx replies return `.Http_Error`. Malformed
  responses return `.Invalid_Json` or `.Protocol_Error`; SSE parser failures
  return `.Sse_Error`.

## Errors and ownership

`Error` is a plain `enum u8` containing `None`, `Invalid_Argument`,
`Invalid_Json`, `Protocol_Error`, `Rpc_Error`, `Method_Not_Found`,
`Invalid_Params`, `Http_Error`, `Sse_Error`, `Closed`, `Eof` and
`Out_Of_Memory`. The library never uses `context.temp_allocator`; all
allocations use explicit allocators or `context.allocator` defaults.

## Files

| File | Responsibility |
| --- | --- |
| `types.odin` | `PROTOCOL_VERSION`, `Error`, handler types and tool/resource/prompt definitions. |
| `protocol.odin` | JSON-RPC error codes, MCP method names, compact JSON writers, result helpers, Cursor request/response parsers. |
| `server_core.odin` | Zero-init `Server` registry, method dispatch and `server_handle_line`. |
| `stdio.odin` | Zero-init `Stdio_Framer` line splitter and `write_framed_line`. |
| `http_client.odin` | Streamable HTTP client with JSON + SSE replies and `Mcp-Session-Id` management. |
| `mcp_test.odin` | Server lifecycle and errors, framing split-chunk tests, loopback HTTP JSON/SSE/session and error tests. |

## Verification

```sh
VET="-vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors"
odin check lib/net/mcp -collection:onaz=lib -no-entry-point $VET
odin check lib/net/mcp -collection:onaz=lib -no-entry-point -target:windows_amd64 $VET
odin check lib/net/mcp -collection:onaz=lib -no-entry-point -target:darwin_arm64 $VET
odin test lib/net/mcp -collection:onaz=lib $VET -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```
