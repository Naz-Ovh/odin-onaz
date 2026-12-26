# onaz:sdk/anthropic

A lean pure-Odin Anthropic Messages API SDK over `onaz:net/http`,
`onaz:net/sse` and `onaz:encoding/njson`. It supports synchronous
`POST /v1/messages`, typed SSE streaming, tool use, prompt caching
(`cache_control`), token counting, model listing and a raw `do_request`
escape hatch. Requests are written directly with `njson` scalar writers and
Responses/SSE frames are decoded zero-DOM through `njson.Cursor`.

Import it as `import "onaz:sdk/anthropic"` with `-collection:onaz=<repo>/lib`.

## Quick start

```odin
import "core:os"
import "onaz:sdk/anthropic"

api_key := os.get_env("ANTHROPIC_API_KEY", context.allocator)
defer delete(api_key, context.allocator)
client: anthropic.Client
err := anthropic.client_init(&client, anthropic.Config{
	api_key = api_key,
})
if err != .None {
	return
}
defer anthropic.client_destroy(&client)

resp, err := anthropic.messages_create(&client, &anthropic.Message_Request{
	model = "claude-sonnet-4-20250514",
	max_tokens = 256,
	system = "Be concise.",
	messages = []anthropic.Message{
		{role = "user", content = "Hello!"},
	},
})
if err != .None {
	return
}
defer anthropic.message_response_destroy(&resp)
```

`client_init` copies `api_key`, `base_url`, `api_version` and `beta` into
client-owned storage. Empty `base_url` uses `DEFAULT_BASE_URL`
(`https://api.anthropic.com`), empty `api_version` uses
`DEFAULT_API_VERSION` (`2023-06-01`), trailing slashes are trimmed from
`base_url`, and an empty `api_key` fails with `.Invalid_Argument`.
`Config.extra_headers` and `Config.http_options` are borrowed for the
client's lifetime. By default the client owns one `http.Pool` and reuses
keep-alive connections across requests (idle connections expire with
`http.DEFAULT_POOL_IDLE_TIMEOUT`); set `Config.no_connection_reuse = true` to
dial fresh per request. `client_destroy` closes every idle pooled connection
and frees the pool. Idle expiry is lazy (checked at the next use); when the app
goes to the background, close every idle socket at once:

```odin
closed := anthropic.client_close_idle(&client) // returns how many idle connections were closed
```

Connections in use are left alone, and `client_close_idle` is safe on nil or
with `no_connection_reuse`. `stream_close` discards an unfinished streaming
response connection instead of draining a live SSE body. Standard headers are
`x-api-key`, `anthropic-version`,
optional `anthropic-beta` (when `beta` is set), and `Content-Type:
application/json`; a caller-supplied header with the same name wins.
API keys never appear in error messages.

## Requests and content blocks

`Message_Request` covers `model`, `max_tokens`, `system` (string) or
`system_blocks` (content blocks with `cache_control`), `messages`, `tools`,
`tool_choice`, `temperature`, `top_p`, `top_k`, `stop_sequences`, `stream`
and `thinking`.

`Message.content` is a plain string. When `Message.blocks` is non-empty the
request sends an array of `Content_Block` values instead. A
`Content_Block` supports:

- `type = "text"`: `text`, optional `cache_control`.
- `type = "tool_use"`: `id`, `name`, raw JSON object `input_json`, optional
  `cache_control`.
- `type = "tool_result"`: `tool_use_id`, string `content` or nested
  `content_blocks`, `is_error`, optional `cache_control`.
- `type = "thinking"`: `thinking` and `signature`.
- `type = "redacted_thinking"`: `data`.

Prompt caching uses `Cache_Control{type = "ephemeral"}` (or
`CACHE_EPHEMERAL`) on text/tool blocks, system blocks or `Tool_Def`.
Tool definitions carry `name`, optional `description`, raw JSON schema
`input_schema` and optional `cache_control`. Empty `input_schema` defaults to
`{"type":"object","properties":{}}`.

Synchronous response blocks expose `type`, `text`, `id`, `name`,
`input_json` (raw JSON object text), `tool_use_id`, `content`/`content_blocks`,
`is_error`, `thinking`, `signature` and `data`. `Message_Response` carries
`id`, `type`, `role`, `model`, `stop_reason`, `stop_sequence`, `content`,
`usage` (`input_tokens`, `output_tokens`, `cache_creation_input_tokens`,
`cache_read_input_tokens`) and `has_usage`. Release it with
`message_response_destroy`.

## Streaming

```odin
stream, err := anthropic.messages_stream(&client, &req)
if err != .None {
	return
}
defer anthropic.stream_close(&stream)

for {
	ev: anthropic.Stream_Event
	ok, nerr := anthropic.stream_next(&stream, &ev)
	if !ok {
		if nerr == .Eof {
			break
		}
		return
	}
	switch ev.kind {
	case .Content_Block_Delta:
		switch ev.delta_type {
		case "text_delta":         use(ev.text)
		case "input_json_delta":   use(ev.partial_json)
		case "thinking_delta":     use(ev.thinking)
		case "signature_delta":    use(ev.signature)
		}
	case .Message_Start: use(ev.message)
	case .Content_Block_Start: use(ev.content_block)
	case .Message_Delta: use(ev.usage)
	case .Error: use(ev.api_error)
	case .Content_Block_Stop, .Message_Stop, .Ping, .Unknown:
	}
	anthropic.stream_event_destroy(&ev)
}
```

`messages_stream` sets `stream = true`, validates a 2xx response and
`text/event-stream` content type, and parses non-2xx bodies into
`Api_Error_Info` before destroying the HTTP result. `stream_next` returns one
owned `Stream_Event` at a time covering `message_start`,
`content_block_start`, `content_block_delta` (`text_delta`,
`input_json_delta`, `thinking_delta`, `signature_delta`),
`content_block_stop`, `message_delta`, `message_stop`, `ping`, `error` and
`unknown`. Destroy each event with `stream_event_destroy`. Clean end of
stream returns `(false, .Eof)`; a closed stream returns `(false, .Closed)`.
`stream_close` destroys the HTTP result and SSE parser and is idempotent.

## Endpoints and escape hatch

- `messages_create(client, req, error_info := nil, allocator := context.allocator) -> (Message_Response, Error)`
  calls `POST /v1/messages`.
- `messages_stream(client, req, error_info := nil, allocator := context.allocator) -> (Message_Stream, Error)`
  opens a streaming `POST /v1/messages`.
- `messages_count_tokens(client, req, error_info := nil, allocator := context.allocator) -> (i64, Error)`
  calls `POST /v1/messages/count_tokens` and omits `max_tokens`.
- `list_models(client, params := List_Models_Params{}, error_info := nil, allocator := context.allocator) -> (Models_Response, Error)`
  calls `GET /v1/models` with optional `limit`, `after_id` and `before_id`.
  Release the result with `models_response_destroy`.
- `do_request(client, method, path, body := nil, extra_headers := nil, error_info := nil, allocator := context.allocator) -> (Raw_Response, Error)`
  sends a raw request relative to `base_url` (or an absolute `http(s)://`
  path) and returns the status, copied headers and owned body. Release with
  `raw_response_destroy`.

On any non-2xx response the public calls return `.Api_Error`. When
`error_info` is non-nil, `Api_Error_Info` is filled from the Anthropic
`{"type":"error","error":{"type":...,"message":...}}` envelope plus the
`status`, `request-id` and `retry-after` response headers. Release it with
`api_error_destroy`.

## Sans-I/O helpers

- `encode_message_request(req, allocator := context.allocator) -> ([]u8, Error)`
  serializes a `Message_Request` into an owned JSON body. Invalid arguments
  (nil request, empty model/messages, non-positive `max_tokens`, empty role,
  empty message content, tool name or malformed JSON object schema/input)
  return `.Invalid_Argument`.
- `parse_message_response(body, allocator := context.allocator) -> (Message_Response, Error)`
  decodes a synchronous response body.
- `parse_stream_event(data, allocator := context.allocator) -> (Stream_Event, Error)`
  decodes one Anthropic SSE `data:` JSON payload into an owned event.

All three use the supplied allocator; library code never touches
`context.temp_allocator`. Every error path destroys HTTP results and SSE
state.

## Tests

`anthropic_test.odin` runs offline codec tests under a tracking allocator
(encode, parse response, tool_use/tool_result, `cache_control`, usage, every
SSE event kind, escape decoding, malformed JSON and zero leaks) plus a
loopback HTTP/SSE server covering `messages_create`, headers, `Api_Error`,
`messages_count_tokens`, `list_models`, `do_request` and the complete
streaming sequence.

    odin check lib/sdk/anthropic -collection:onaz=lib -no-entry-point -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
    odin test lib/sdk/anthropic -collection:onaz=lib -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
