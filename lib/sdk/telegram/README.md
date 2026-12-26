# onaz:sdk/telegram

Lean pure-Odin Telegram Bot API SDK over `onaz:net/http`,
`onaz:net/http/multipart` and `onaz:encoding/njson`. It covers core
messaging, inline keyboards, multipart photo/document uploads, `getUpdates`
long polling, webhook update parsing with constant-time secret verification,
callback query answering and a raw `call_method` escape hatch.

Import it as `import "onaz:sdk/telegram"` with `-collection:onaz=lib`.

## Quick start

```odin
import "onaz:sdk/telegram"

client: telegram.Client
if err := telegram.client_init(&client, telegram.Config{token = token}); err != .None {
	return err
}
defer telegram.client_destroy(&client)

markup := telegram.Inline_Keyboard_Markup{
	rows = [][]telegram.Inline_Keyboard_Button{
		{{text = "Approve", callback_data = "ok"}, {text = "Docs", url = "https://example.com"}},
	},
}
msg, err := telegram.send_message(&client, chat_id, "Hello", markup)
if err != .None {
	return err
}
defer telegram.message_destroy(&msg)
```

`Config.base_url` defaults to `DEFAULT_BASE_URL` (`https://api.telegram.org`);
set it to a local Bot API server or loopback endpoint for offline tests.
`client_init` clones `token` and `base_url`; `http_options.headers` stays
borrowed. All returned owned values have a matching `*_destroy` helper.
By default the client owns one `http.Pool` and reuses keep-alive connections
across requests; set `Config.no_connection_reuse = true` to dial fresh per
request. `client_destroy` closes every idle pooled connection and frees the
pool. Idle expiry is lazy (checked at the next use); when the app goes to the
background, close every idle socket at once:

```odin
closed := telegram.client_close_idle(&client) // returns how many idle connections were closed
```

Connections in use are left alone, and `client_close_idle` is safe on nil or
with `no_connection_reuse`. Long polling and multipart uploads fully read their
response before the connection returns to the pool.

## Endpoints

Every typed endpoint accepts an optional `api_error: ^Api_Error_Info = nil`
out-parameter and `allocator := context.allocator`. On `Api_Error` the error
envelope (`error_code`, `description`, `retry_after`, `http_status`) is filled.

- `get_me(c, api_error, allocator) -> (User, Error)`
- `send_message(c, chat_id, text, reply_markup = {}, api_error, allocator) -> (Message, Error)`
- `edit_message_text(c, chat_id, message_id, text, reply_markup = {}, api_error, allocator) -> (Message, Error)`
- `delete_message(c, chat_id, message_id, api_error, allocator) -> (bool, Error)`
- `send_photo(c, chat_id, filename, data, caption = "", reply_markup = {}, api_error, allocator) -> (Message, Error)`
- `send_document(c, chat_id, filename, data, caption = "", reply_markup = {}, api_error, allocator) -> (Message, Error)`
- `answer_callback_query(c, callback_query_id, text = "", show_alert = false, api_error, allocator) -> (bool, Error)`
- `get_updates(c, offset = 0, timeout_sec = 0, limit = 0, api_error, allocator) -> ([]Update, Error)`
- `set_webhook(c, url, secret_token = "", drop_pending_updates = false, api_error, allocator) -> (bool, Error)`
- `delete_webhook(c, drop_pending_updates = false, api_error, allocator) -> (bool, Error)`
- `call_method(c, method_name, json_body, allocator) -> (result_json: []u8, api_err: Api_Error_Info, err: Error)`

`send_photo` and `send_document` build `multipart/form-data` bodies with
`onaz:net/http/multipart` streaming writer fields (`chat_id`, optional
`caption`, optional `reply_markup`) and a `photo`/`document` file part.

## Sans-I/O helpers

- `parse_update(data, allocator) -> (Update, Error)` decodes one Update JSON
  object via zero-DOM `njson` cursor reads into owned strings.
- `parse_updates_response(data, allocator) -> ([]Update, Api_Error_Info, Error)`
  decodes a full `{ok, result, error_code, description, parameters}` envelope.
- `verify_webhook_secret(expected, header_value) -> bool` compares the
  `X-Telegram-Bot-Api-Secret-Token` header with
  `core:crypto.compare_constant_time` and zero allocations. An empty expected
  secret never matches.

Release updates with `updates_destroy`, individual updates with
`update_destroy`, and errors with `api_error_destroy`.

## Files

- `types.odin` — public types, errors, destructors and JSON request builders.
- `codec.odin` — njson update/envelope decoding and webhook verification.
- `client.odin` — client lifecycle, HTTP transport, multipart and endpoints.
- `telegram_test.odin` — offline and loopback HTTP tests.

## Tests

`odin test lib/sdk/telegram -collection:onaz=lib -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`
runs offline tests for webhook secret verification, inline keyboard encoding,
update/envelope/error parsing with `retry_after`, plus a loopback HTTP server
covering `get_me`, `send_message`, multipart `send_document`, `get_updates`,
`answer_callback_query`, `call_method` and an API error path.
