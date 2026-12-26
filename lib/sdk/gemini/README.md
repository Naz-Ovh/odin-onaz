# onaz:sdk/gemini

A lean pure-Odin Google Gemini REST SDK built over `onaz:net/http`,
`onaz:net/sse` and `onaz:encoding/njson`. It supports `generateContent`,
SSE streaming with `streamGenerateContent?alt=sse`, `embedContent`, model
listing, system instructions, function declarations and tool config,
structured JSON output, multimodal inline base64 parts, and a raw
`do_request` escape hatch.

Import it as `import "onaz:sdk/gemini"` with `-collection:onaz=<repo>/lib`.

## Quick start

```odin
import "core:os"
import "onaz:sdk/gemini"

api_key := os.get_env("GEMINI_API_KEY", context.allocator)
defer delete(api_key, context.allocator)
client: gemini.Client
if err := gemini.client_init(&client, gemini.Config{
	api_key = api_key,
	// base_url defaults to gemini.DEFAULT_BASE_URL;
	// use a custom URL for proxies or loopback tests.
}); err != .None {
	// handle
}
defer gemini.client_destroy(&client)

req := gemini.Generate_Request{
	contents = []gemini.Content{{
		role = "user",
		parts = []gemini.Part{{text = "Hello in one sentence."}},
	}},
}
resp, err := gemini.generate_content(&client, "gemini-2.0-flash", req)
if err != .None {
	// err is one of the gemini.Error values.
	return
}
defer gemini.generate_response_destroy(&resp)
if len(resp.candidates) > 0 {
	for part in resp.candidates[0].content.parts {
		// part.text
	}
}
```

The API key is sent only in the `x-goog-api-key` header. It is never placed
in a URL query string or in generated error messages.

## Configuration

- `DEFAULT_BASE_URL` is `"https://generativelanguage.googleapis.com/v1beta"`.
- `Config` carries `api_key`, `base_url`, `extra_headers` and
  `http_options`. `client_init` copies `api_key` and `base_url` (trimming
  trailing slashes) with the supplied allocator; `extra_headers` and
  `http_options` are borrowed for the client's lifetime.
- `http.Options` fields such as timeouts, TLS roots, proxy, pool and body
  caps pass through unchanged. By default the client owns one `http.Pool` and
  reuses keep-alive connections across requests; set
  `Config.no_connection_reuse = true` to dial fresh per request.
  `client_destroy` closes every idle pooled connection and frees the pool.
  Idle expiry is lazy (checked at the next use); when the app goes to the
  background, close every idle socket at once:

  ```odin
  closed := gemini.client_close_idle(&client) // returns how many idle connections were closed
  ```

  Connections in use are left alone, and `client_close_idle` is safe on nil or
  with `no_connection_reuse`. `Config.extra_headers` and
  `http_options.headers` are merged into the request headers; the managed
  `x-goog-api-key` and default `Content-Type: application/json` are added
  when absent.
- A zero `Client` is not initialized; call `client_init` with a non-empty `api_key` and `client_destroy` to free owned strings.

## Generate requests

`Generate_Request` holds `contents`, optional `system_instruction`,
`tools` / `tool_config`, and `generation_config`.

- `Part` supports `text`, `inline_data` (`Inline_Data{mime_type, data}` with
  raw base64), `function_call` (`Function_Call{name, args}`) and
  `function_response` (`Function_Response{name, response}`).
- `Function_Call.args`, `Function_Response.response`,
  `Function_Declaration.parameters` and `Generation_Config.response_schema`
  are raw JSON strings emitted directly into the request body. Empty raw
  strings omit the field (or encode `{}` for call args / responses); invalid
  JSON fails encoding with `Error.Invalid_Json`.
- `Generation_Config` supports `temperature`, `top_p`, `top_k`,
  `candidate_count`, `max_output_tokens`, `stop_sequences`,
  `response_mime_type`, `response_schema`, `presence_penalty`,
  `frequency_penalty`, `seed` and `response_logprobs`. Optional numeric and
  boolean fields use `Maybe(T)` so zero values can be sent deliberately.
- `Tool{function_declarations = []Function_Declaration{...}}` declares
  functions; `Tool_Config` optionally carries `Function_Calling_Config{mode,
  allowed_function_names}`.

## API

All fallible procs are `@(require_results)` and return `Error`. Allocating
results own their strings and slices with the supplied allocator (default
`context.allocator`) and expose a `*_destroy` proc.

- `client_init(client, config, allocator) -> Error` /
  `client_destroy(client)`.
- `encode_generate_request(req, allocator) -> ([]u8, Error)` — sans-I/O
  zero-DOM request encoder. Free the returned bytes with `delete(bytes, allocator)`.
- `parse_generate_response(body, allocator) -> (Generate_Response, Error)` —
  sans-I/O `njson.Cursor` decoder with no DOM allocation. Release with
  `generate_response_destroy`.
- `generate_content(client, model, req, error_info := nil, allocator) ->
  (Generate_Response, Error)` — POSTs
  `/models/<model>:generateContent`. A leading `models/` on `model` is
  accepted and not duplicated.
- `stream_generate_content(client, model, req, error_info := nil,
  allocator) -> (Generate_Stream, Error)` — POSTs
  `/models/<model>:streamGenerateContent?alt=sse` and returns after the
  response head. `stream_next(&stream) -> (Generate_Response, Error)` yields
  each decoded SSE `data:` event; clean end of stream is `Error.Eof`. Destroy
  every returned response with `generate_response_destroy`. Always call
  `stream_close(&stream)` on success, error and EOF paths; it is idempotent.
- `embed_content(client, model, req, error_info := nil, allocator) ->
  (Embed_Response, Error)` — POSTs `/models/<model>:embedContent`.
  `Embed_Request` carries `content`, optional `model`, `task_type`, `title`
  and `output_dimensionality`. Release with `embed_response_destroy`.
- `list_models(client, page_size := 0, page_token := "", error_info := nil,
  allocator) -> (List_Models_Response, Error)` — GETs `/models` with optional
  URL-encoded paging. Release with `list_models_response_destroy`.
- `do_request(client, method, path, query := "", body := nil,
  extra_headers := nil, error_info := nil, allocator)` — sends one raw
  authenticated request to `base_url + path + query` and returns
  `(Raw_Response, Error)`. It returns any 2xx status with copied headers and
  owned body; release with `raw_response_destroy`. Non-2xx responses become
  `Error.Api_Error`.

## Errors

`Error` is a plain enum: `None`, `Invalid_Argument`, `Http_Error`,
`Sse_Error`, `Api_Error`, `Invalid_Json`, `Closed`, `Eof`, `Out_Of_Memory`.

On a non-2xx response the SDK parses the Google error envelope into
`Api_Error_Info{code, message, status, http_status}` and returns
`Error.Api_Error`. Pass a non-nil `error_info` to the endpoint call to
receive it; release it with `api_error_destroy`. When `error_info` is nil
the parsed strings are freed automatically. Malformed or non-JSON error
bodies still return `Error.Api_Error` with `http_status` set and empty
`message`/`status`.

Response decoding uses `njson.Cursor` directly, owning only the returned
strings and slices. All public responses are valid zero values, and every
`*_destroy` proc is safe on `nil` and idempotent.

## Multimodal and structured JSON example

```odin
req := gemini.Generate_Request{
	contents = []gemini.Content{{
		role = "user",
		parts = []gemini.Part{
			{text = "Describe this image as JSON."},
			{inline_data = gemini.Inline_Data{
				mime_type = "image/png",
				data = base64_png,
			}},
		},
	}},
	generation_config = gemini.Generation_Config{
		response_mime_type = "application/json",
		response_schema = `{"type":"object","properties":{"caption":{"type":"string"}},"required":["caption"]}`,
	},
}
```

## Files

- `types.odin` — public types, errors, config/client and owned destructors.
- `codec.odin` — zero-DOM request encoding (njson string writer and raw JSON
  passthrough) plus cursor decoding primitives, embed and API error parsing.
- `client.odin` — client lifecycle, URL/header building, auth injection,
  `do_request`, `generate_content`, `embed_content`, `list_models`.
- `stream.odin` — `Generate_Stream`, `parse_generate_response` and response
  part decoders, `stream_generate_content`, `stream_next`, `stream_close`.
- `gemini_test.odin` — offline codec tests, tracking-allocator leak check and
  loopback HTTP/SSE tests covering auth, streaming, embeddings, models,
  tool calls, structured JSON and API errors.
