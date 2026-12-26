# onaz:sdk/openai

A lean, high-speed pure-Odin OpenAI-compatible SDK. It targets OpenAI out of
the box and works with OpenRouter, Groq, DeepSeek, Ollama, vLLM, xAI, Together
and local servers by changing `Config.base_url`. Requests use zero-DOM `njson`
serialization; streaming SSE deltas decode directly through `njson.Cursor`
without building a DOM per token. Import it as `import "onaz:sdk/openai"`
with `-collection:onaz=<repo>/lib`.

## Quick start

```odin
import "core:os"
import "onaz:sdk/openai"

api_key := os.get_env("OPENAI_API_KEY", context.allocator) // may be empty for local Ollama/vLLM
defer delete(api_key, context.allocator)
client: openai.Client
if err := openai.client_init(&client, openai.Config{
	api_key = api_key,
	// base_url = "http://127.0.0.1:11434/v1", // default is DEFAULT_BASE_URL
	// organization = "org-...", project = "proj-...",
	// extra_headers = []http.Header{{name = "X-Title", value = "my-app"}},
}); err != .None {
	// handle
}
defer openai.client_destroy(&client)

req := openai.Chat_Request{
	model = "gpt-4o-mini",
	messages = []openai.Message{{role = "user", content = "Say hello"}},
}
resp, err := openai.chat_completions(&client, &req)
if err == .None {
	defer openai.chat_response_destroy(&resp)
	// resp.content, resp.tool_calls, resp.finish_reason, resp.usage
}
```

`DEFAULT_BASE_URL` is `"https://api.openai.com/v1"`. Trailing slashes on a
custom `base_url` are trimmed. An empty `api_key` sends no `Authorization`
header. `organization`, `project`, `extra_headers` and `http_options` are
optional; `extra_headers` and `http_options.headers` are cloned by
`client_init`. A zero `Client` value is valid and uses the defaults.
By default the client owns one `http.Pool` and reuses keep-alive connections
across requests; set `Config.no_connection_reuse = true` to dial fresh per
request. `client_destroy` closes every idle pooled connection and frees the
pool. Idle expiry is lazy (checked at the next use); when the app goes to the
background, close every idle socket at once:

```odin
closed := openai.client_close_idle(&client) // returns how many idle connections were closed
```

Connections in use are left alone, and `client_close_idle` is safe on nil or
with `no_connection_reuse`. Stream close discards an unfinished SSE response
connection instead of draining it.

## Typed endpoints

All fallible/allocating procedures are `@(require_results)`. Typed endpoints
take an optional `api_error: ^Api_Error_Info = nil` out-parameter: on a non-2xx
response they return `.Api_Error` and fill it (status, `message`, `type`,
`param`, `code`, `retry_after_sec` parsed from `Retry-After`). Release it with
`api_error_destroy` when non-nil. An empty/default `api_error` pointer
discards the parsed error safely. API keys never appear in error data.

- `chat_completions(c, req, api_error := nil, allocator := context.allocator) -> (Chat_Response, Error)` —
  synchronous `POST /chat/completions`; `Chat_Response` owns its strings and
  `tool_calls` (release with `chat_response_destroy`).
- `chat_completions_stream(c, req, allocator := context.allocator) -> (Chat_Stream, Error)`,
  `chat_stream_next(stream) -> (Chat_Chunk, Error)`,
  `chat_stream_close(stream)` — streaming `POST /chat/completions` over
  `onaz:net/sse`. `chat_completions_stream` forces `stream = true`; set
  `Chat_Request.include_usage` to request a final usage chunk. Each non-`.Eof`
  chunk owns strings and `tool_calls` (release with `chat_chunk_destroy`).
  `[DONE]` and clean SSE end return `.Eof`. Content, `reasoning_content` /
  `reasoning`, refusal and tool-call deltas (`Tool_Call.index`, `id`, `type`,
  `name`, partial `arguments`) are returned as they arrive. `chat_stream_close`
  is idempotent.
- `embeddings_create(c, req, api_error := nil, allocator := context.allocator) -> (Embedding_Response, Error)` —
  `POST /embeddings`; `Embedding_Request.input` sends a single string and
  `inputs` sends a batch array (batch wins when both are set). Release the
  response with `embedding_response_destroy`.
- `models_list(c, api_error := nil, allocator := context.allocator) -> (Models_Response, Error)` —
  `GET /models`; release with `models_response_destroy`.
- `files_upload(c, filename, purpose, data, content_type := "application/octet-stream", api_error := nil, allocator := context.allocator) -> (File_Object, Error)` —
  `POST /files` as `multipart/form-data` built with `onaz:net/http/multipart`
  (the `purpose` field plus a `file` part). `data` is borrowed bytes, not a
  path. Release the result with `file_object_destroy`.
- `responses_create(c, req, api_error := nil, allocator := context.allocator) -> (Responses_Response, Error)`,
  `responses_stream`, `responses_stream_next`, `responses_stream_close` —
  synchronous and SSE streaming `POST /responses` variants. Responses events
  with `type`, `delta`, `text` and completed `response` payloads (including
  `output_text`, tool calls and usage) are decoded. Release responses with
  `responses_response_destroy` and chunks with `responses_chunk_destroy`.

`Chat_Request` supports tools (`Tool_Def.parameters` is raw JSON schema text;
optional `strict`), `tool_choice`, `parallel_tool_calls`, structured output
via `Response_Format` (`type = "json_schema"` with raw JSON `schema`,
`name`, `description`, `strict`; or `"json_object"` / `"text"`), sampling
knobs, stop sequences, seed, user, stream and stream usage. `Message.content`
is emitted as JSON `null` for an assistant message with tool calls and empty
content; assistant/request tool calls use `Tool_Call.id`, `type`, `name` and
`arguments`.

## Streaming example

```odin
stream, err := openai.chat_completions_stream(&client, &req)
if err != .None {
	// handle
}
defer openai.chat_stream_close(&stream)

for {
	chunk, cerr := openai.chat_stream_next(&stream)
	if cerr == .Eof { break }
	if cerr != .None { break }
	// consume chunk.content, chunk.reasoning_content, chunk.tool_calls, chunk.usage
	openai.chat_chunk_destroy(&chunk)
}
```

## Raw escape hatch

```odin
body, status, api_err, err := openai.do_request(
	&client, .POST, "/provider/specific", transmute([]u8)string(`{"x":1}`),
)
```

`do_request(c, method, path, body, content_type := "application/json", allocator := context.allocator) -> (resp_body, status, api_err, err)`
joins `path` onto `base_url` (absolute `http(s)://` paths are also accepted),
adds configured auth/organization/project/extra headers, and returns any 2xx
body owned by `allocator` (delete it with that allocator). Non-2xx responses
return `.Api_Error` with `status`, the parsed `api_err` (release with
`api_error_destroy`) and no body. Transport/read failures return `.Http_Error`.

## Pure codecs

The offline/benchmark-facing helpers are sans-I/O:

- `encode_chat_request(req, allocator := context.allocator) -> ([]u8, Error)`:
  validates model/messages/roles and serializes directly into an owned buffer
  via `njson` (no DOM).
- `parse_chat_response(body, allocator := context.allocator) -> (Chat_Response, Error)`
- `parse_chat_chunk(data, allocator := context.allocator) -> (Chat_Chunk, Error)`:
  decodes one SSE `data` payload (no `data: ` prefix) with `njson.Cursor`.

Malformed JSON and trailing garbage return `.Invalid_Json`; allocation failure
returns `.Out_Of_Memory`. Owned results always carry their allocator so their
`*_destroy` procedures and `chat_stream_close` / `api_error_destroy` are safe
on zero values and repeated calls.

## Files

- `types.odin` — public types, errors, defaults, destructors, plus the
  embedding codecs and shared Responses content-part helpers.
- `codec.odin` — `njson` request writer (`encode_chat_request`), zero-DOM
  `Dec` cursor wrapper, usage/tool-call/message decoders.
- `client.odin` — cloned client config, auth/header/URL builders, `do_request`,
  typed endpoints and embedding/model/file/Responses creation paths.
- `stream.odin` — `Chat_Stream` / `Responses_Stream` SSE drivers,
  `parse_chat_response`, `parse_chat_chunk` and Responses payload codecs.
- `openai_test.odin` — offline codec checks and loopback HTTP/SSE server tests.
- `README.md` — this file.

## Tests

`openai_test.odin` runs offline codec checks (chat request encoding, sync
response parsing, tool calls, `json_schema` structured output, reasoning and
usage chunks, malformed JSON) and loopback HTTP/SSE tests covering chat sync
and chunked streaming with tool-call deltas and `data: [DONE]`, embeddings
(batch input, empty key, custom `base_url`), models list, multipart file
upload, API error + `Retry-After` parsing, `do_request` raw calls, and
synchronous/streaming Responses. It needs no internet and runs leak-free with
`-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
