# onaz:sdk/discord

A lean pure-Odin Discord v10 SDK over `onaz:net/http`, `onaz:net/ws`,
`onaz:net/http/multipart`, `onaz:encoding/njson` and
`core:crypto/ed25519`. It covers REST bot calls (messages, embeds, file
attachments, channels, guilds via raw requests, global slash commands),
webhook execution, zero-allocation Ed25519 interaction verification, rate-limit
header extraction, and a sans-I/O Gateway v10 codec with a thin WebSocket
driver.

Import it as `import "onaz:sdk/discord"` with `-collection:onaz=<repo>/lib`.

## Quick start

```odin
import "core:os"
import "onaz:sdk/discord"

bot_token := os.get_env("DISCORD_BOT_TOKEN", context.allocator)
defer delete(bot_token, context.allocator)
client: discord.Client
if err := discord.client_init(&client, discord.Config{
	bot_token = bot_token,
	// base_url defaults to discord.DEFAULT_API_URL;
	// override it for proxies or loopback tests.
}); err != .None {
	// handle
}
defer discord.client_destroy(&client)

msg, err := discord.send_message(&client, "1234567890", discord.Message_Params{
	content = "Hello!",
	embeds = []discord.Embed{{
		title = "Status",
		description = "All green",
		color = 0x00FF00,
	}},
})
if err == .None {
	defer discord.message_destroy(&msg)
	// msg.id, msg.channel_id, msg.content ...
}

hook_client: discord.Client
_ = discord.client_init(&hook_client, discord.Config{
	// webhook-only clients need no bot token
})
defer discord.client_destroy(&hook_client)
hook_msg, herr := discord.execute_webhook(
	&hook_client,
	"https://discord.com/api/webhooks/ID/TOKEN",
	discord.Message_Params{content = "Webhook ping"},
	true, // wait=true returns the created message
)
if herr == .None {
	defer discord.message_destroy(&hook_msg)
}
```

`client_init` clones `bot_token`, `base_url` and `user_agent`; an empty
`bot_token` is allowed for webhook clients. `http_options` is borrowed and its
headers, pool, proxy, timeout and TLS settings pass through. `client_destroy`
frees cloned strings and the cached last rate-limit snapshot.
By default the client owns one `http.Pool` and reuses keep-alive connections
across requests; set `Config.no_connection_reuse = true` to dial fresh per
request. `client_destroy` closes every idle pooled connection and frees the
pool. Idle expiry is lazy (checked at the next use); when the app goes to the
background, close every idle socket at once:

```odin
closed := discord.client_close_idle(&client) // returns how many idle connections were closed
```

Connections in use are left alone, and `client_close_idle` is safe on nil or
with `no_connection_reuse`. Multipart uploads fully read their response before
the connection returns to the pool.

## REST API

All fallible procs are `@(require_results)` and return `Error`. Request
descriptors (`Message_Params`, `Embed`, `Embed_Field`, `File_Attachment`,
`Slash_Command.options_json`) borrow their strings and slices for the call.
Decoded results own their strings through the supplied allocator (default
`context.allocator`) and expose destructors.

- `send_message(client, channel_id, params, error_info := nil, allocator) ->
  (Message, Error)` — POST `/channels/{id}/messages`.
- `send_message_with_files(client, channel_id, params, files, error_info :=
  nil, allocator) -> (Message, Error)` — multipart upload with a `payload_json`
  field and `files[0]`, `files[1]`, ... file parts.
- `edit_message(client, channel_id, message_id, params, error_info := nil,
  allocator) -> (Message, Error)` — PATCH one message.
- `delete_message(client, channel_id, message_id, error_info := nil,
  allocator) -> Error` — DELETE one message (204).
- `get_channel(client, channel_id, error_info := nil, allocator) -> (Channel,
  Error)` — GET one channel; release with `channel_destroy`.
- `register_global_command(client, application_id, command, error_info := nil,
  allocator) -> (Slash_Command, Error)` — POST
  `/applications/{id}/commands`; release with `slash_command_destroy`.
- `execute_webhook(client, webhook_url, params, wait := false, error_info :=
  nil, allocator) -> (Message, Error)` — POSTs the full webhook URL directly and
  never adds the bot token. `wait = true` appends `?wait=true`.
- `request_raw(client, method, path_or_url, body := nil, content_type :=
  "application/json", allocator) -> (resp_body: []u8, status: u16, rate:
  Rate_Limit, api_err: Api_Error_Info, err: Error)` — any REST call; relative
  paths join `base_url`, absolute URLs pass through. Free `resp_body`, call
  `rate_limit_destroy(&rate)` and `api_error_destroy(&api_err)`.

### Errors and rate limits

Non-2xx responses are `.Api_Error`; HTTP 429 is `.Rate_Limited`. Pass a
non-nil `error_info` to any endpoint to receive `Api_Error_Info{status, code,
message, rate_limit}`; otherwise it is destroyed internally. `Api_Error_Info`
and `Rate_Limit` own their `bucket` string and expose `api_error_destroy` /
`rate_limit_destroy`.

Every response parses `X-RateLimit-Limit`, `X-RateLimit-Remaining`,
`X-RateLimit-Reset-After`, `X-RateLimit-Bucket`, `X-RateLimit-Global` and
`Retry-After` into `Rate_Limit{limit, remaining, reset_after, bucket, global,
retry_after}`. The last snapshot is available as `client.last_rate_limit` and
freed by `client_destroy`. `parse_rate_limit_headers(headers, allocator)` is
public for custom transports.

Bot and webhook tokens are never embedded in error messages; API errors only
decode the `message` and `code` fields of Discord's JSON envelope.

### Embed serialization

`encode_message_params(params, allocator)` returns owned compact JSON bytes
and is used by messages, edits and webhooks. It emits `content`, `embeds`
(`title`, `description`, `url`, `color`, `fields`, `footer`, `image`,
`thumbnail`, `author`, `timestamp`), `tts`, webhook `username` / `avatar_url` /
`thread_name`, and `flags`.

## Interactions

`verify_interaction_signature(public_key_hex, signature_hex, timestamp, body)
-> bool` verifies Discord's `X-Signature-Ed25519` header over
`timestamp || body` with the application's 32-byte public key. Hex decoding
and Ed25519 verification are strict; timestamps and hex must be exact length,
and malformed input returns `false`. The signed message is assembled on a
4096-byte stack buffer, so normal interactions allocate zero bytes; oversized
bodies use one scratch allocation from `context.allocator`.

## Gateway v10

The sans-I/O helpers never touch sockets:

- `gateway_encode_identify(token, intents, allocator) -> ([]u8, Error)` — op 2
  Identify with `properties`.
- `gateway_encode_heartbeat(sequence: Maybe(i64), allocator) -> ([]u8, Error)`
  — op 1 Heartbeat; `nil` encodes `null`.
- `gateway_encode_resume(token, session_id, sequence, allocator) -> ([]u8,
  Error)` — op 6 Resume.
- `gateway_parse_frame(data, allocator) -> (Gateway_Frame, Error)` — decodes
  one Gateway JSON frame with `njson.Cursor` without a DOM. It handles
  Dispatch (0), Heartbeat (1), Identify (2), Presence Update (3), Voice State
  Update (4), Resume (6), Reconnect (7), Request Guild Members (8), Invalid
  Session (9), Hello (10) and Heartbeat Ack (11). The returned frame owns
  `event` and raw `data` bytes; release with `gateway_frame_destroy`. Hello
  fills `heartbeat_interval_ms`; Dispatch fills `sequence`, `has_sequence` and
  `event`; Invalid Session fills `invalid_session_resumable`.

The thin `onaz:net/ws` driver wraps those helpers:

```odin
gw, gerr := discord.gateway_connect("wss://gateway.discord.gg/?v=10&encoding=json")
if gerr != .None {
	return
}
defer discord.gateway_close(&gw)

hello, ferr := discord.gateway_next_frame(&gw)
if ferr == .None {
	discord.gateway_frame_destroy(&hello)
	// send identify after Hello, start heartbeat timer at heartbeat_interval_ms
	// discord.gateway_send_heartbeat(&gw) uses the last dispatch sequence
}
```

`gateway_connect`, `gateway_next_frame`, `gateway_send_heartbeat` and
`gateway_close` map `ws.Error` values to `Error.Ws_Error` / `Closed` /
`Out_Of_Memory`. `gateway_close` sends a normal close and always releases the
WebSocket buffers.

## Errors

`Error` is an enum: `None`, `Invalid_Argument`, `Http_Error`, `Ws_Error`,
`Api_Error`, `Invalid_Json`, `Invalid_Signature`, `Rate_Limited`, `Closed`,
`Out_Of_Memory`.

## Files

- `types.odin` — public types, errors, config/client and value destructors.
- `codec.odin` — zero-DOM `njson.Cursor` decoders, JSON writer, embed/message/
  slash-command encoders and rate-limit header parsing.
- `interaction.odin` — zero-allocation Ed25519 interaction verification.
- `gateway.odin` — Gateway v10 payload codec and `onaz:net/ws` driver.
- `client.odin` — REST endpoints, auth, multipart errors, webhooks and raw
  escape hatch.
- `discord_test.odin` — offline crypto/codec tests and loopback HTTP tests.
