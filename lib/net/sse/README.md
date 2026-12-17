# onaz:net/sse

Pure-Odin WHATWG Server-Sent Events (`text/event-stream`) support: a
sans-I/O incremental parser, an encoder, and a thin blocking streaming
client over `onaz:net/http`.

The parser (`parser.odin`) and encoder (`encode.odin`) import no network
or OS package. They can be driven from recorded byte streams, tests, or
any transport. The client (`client.odin`) is the only file that talks to
`onaz:net/http`.

## Layout

| File | Responsibility |
| --- | --- |
| `types.odin` | `CONTENT_TYPE`, default limits, `Error`, `Limits`, `Event`, `event_clone`, `event_destroy`. |
| `parser.odin` | Sans-I/O incremental WHATWG HTML Living Standard section 9.2.6 event-stream parser. |
| `encode.odin` | Sans-I/O writers: `write_event`, `write_comment`, `write_retry`. |
| `client.odin` | Streaming HTTP driver: `Client_Options`, `Stream`, `connect`, `stream_next`, `stream_last_event_id`, `stream_retry_ms`, `stream_close`. |
| `sse_test.odin` | Spec edge cases, 1-byte chunk torture, limits, encoder round-trip, and loopback HTTP client tests. |

## Parser

`Parser` is a valid zero-init value and uses defaults until
`parser_init(&p, limits, allocator)` is called. Call `parser_destroy` to
release buffers; `parser_reset` resets all stream state (including the
last event ID and retry state) while keeping the allocator, limits and
buffer capacity.

```odin
import "onaz:net/sse"

p: sse.Parser
sse.parser_init(&p, sse.Limits{max_line_bytes = 64 * 1024})
defer sse.parser_destroy(&p)

for chunk in body_next(&res) {
	if err := sse.parser_feed(&p, chunk); err != .None {
		return err
	}
	for {
		ev: sse.Event
		ok, err := sse.parser_next(&p, &ev)
		if !ok {
			_ = err
			break
		}
		// ev.event, ev.data, ev.id, ev.retry_ms borrow parser buffers
	}
}
if err := sse.parser_finish(&p); err != sse.Error.None {
	return err
}
// Drain remaining queued events with parser_next; it reports .Eof when done.
```

- `parser_feed(p, chunk) -> Error` consumes a chunk and queues complete
  events. Errors are fatal for that parser instance; queued events remain
  available from `parser_next` first, then `parser_next` returns the
  stored error.
- `parser_next(p, out) -> (ok, err)` returns one complete event. `out`
  borrows parser storage valid until the next `parser_next`,
  `parser_feed`, `parser_reset`, or `parser_destroy`. With no event it
  returns `(false, .None)` before finish, the fatal error after a parse
  error, or `(false, .Eof)` after `parser_finish` has drained.
- `parser_finish(p) -> Error` applies EOF handling: incomplete pending
  lines and undispatched event data are discarded.
- `parser_last_event_id(p) -> string` returns the committed last event
  ID. `parser_retry_ms(p) -> (i64, bool)` returns the latest valid
  reconnection time and whether one was seen.
- `parser_reset(p)` clears all parse state, the committed last event
  ID, retry state, per-stream flags and queued events, but keeps the
  allocator, limits and allocated capacity.
- `parser_feed` after `parser_finish` returns `.Closed`.

### WHATWG parsing behavior

- A single leading UTF-8 BOM (`EF BB BF`) is stripped at stream start,
  including across `parser_feed` chunk boundaries. Later bytes are data.
- Line endings are `\r\n`, `\n`, and bare `\r`; a `\r\n` split across
  chunks is handled as one terminator.
- `:comment` lines are ignored. `field:value` splits on the first
  `:`, strips at most one leading ASCII space from `value`; lines with
  no `:` have an empty value. Field names are case-sensitive; unknown
  fields are ignored.
- `data` lines append their value and a newline. A blank line dispatches
  only when at least one `data` line was seen; the final newline is
  removed and an empty `event` defaults to `"message"`. The `event` and
  `data` buffers reset after every blank line.
- `id` values containing NUL (`0x00`) are ignored. Valid `id` values
  persist as the last event ID across events; an empty `id:` clears it.
  `Event.id` and `Event.has_id` report a valid `id` field from that
  event block; `parser_last_event_id` reports the persistent value.
- `retry` accepts only non-empty ASCII digits `[0-9]+` with overflow
  checked against `i64`; invalid values are ignored. `Event.retry_ms`
  and `Event.has_retry` report a valid `retry` field from that event
  block; `parser_retry_ms` reports the persistent stream value.

### Limits

`Limits{max_line_bytes, max_event_bytes}`: a zero field uses
`DEFAULT_MAX_LINE_BYTES` (256 KiB) or `DEFAULT_MAX_EVENT_BYTES`
(4 MiB). `max_line_bytes` bounds one line's content excluding its line
terminator; a line of exactly the limit is accepted. `max_event_bytes`
bounds the accumulated `data` payload including inserted newlines for
the pending event. Exceeding either returns `.Line_Too_Long` or
`.Event_Too_Large`.

## Encoder

```odin
buf := make([dynamic]u8, context.allocator)
defer delete(buf)

sse.write_event(&buf, sse.Event{
	event = "update",
	data = "line one\nline two",
	id = "42",
	has_id = true,
	retry_ms = 3000,
	has_retry = true,
})
sse.write_comment(&buf, "keep-alive")
sse.write_retry(&buf, 1500)
```

- `write_event(buf, ev) -> Error` appends `event`, `id` (when
  `has_id`), `retry` (when `has_retry`) and one `data: ` line per data
  line, followed by a trailing blank line. Multi-line `data` splits on
  `\n` preserving empty lines; an empty `data` emits one `data: ` line
  so the event still dispatches. CR/LF in `event` or `id`, NUL in
  `id`, CR in `data`, and negative retry values return
  `.Invalid_Argument`.
- `write_comment(buf, text) -> Error` appends `: text\n` (or `:\n`
  for empty text); CR/LF are rejected.
- `write_retry(buf, retry_ms) -> Error` appends `retry: N\n`; a
  negative value is rejected.

The writer uses the target dynamic array's allocator and maps allocation
failure to `.Out_Of_Memory`.

## HTTP streaming client

`connect(url, opts, allocator) -> (Stream, Error)` makes one request
through `onaz:net/http.request` and returns as soon as the response head
arrives. `Client_Options`:

- `method`: `http.Method`; the zero value is `.GET`. `.POST` is
  supported for OpenAI-style streaming APIs.
- `body`: request body slice, borrowed only for the `connect` call.
- `http_options`: passed through to `onaz:net/http` (headers, timeout,
  TLS roots, proxy, pool, cancellation, redirects, decoding, body caps,
  ...).
- `limits`: parser limits.
- `last_event_id`: when non-empty, sent as `Last-Event-ID` unless the
  caller already supplied that header, and used to seed the stream's
  committed last event ID.
- `accept_any_content_type`: skip the `text/event-stream` media type
  check when true.

Header injection: `Accept: text/event-stream`, `Cache-Control: no-cache`
and, when `last_event_id` is non-empty, `Last-Event-ID`. A header the
caller already supplied with the same name (case-insensitive) is never
duplicated; the caller's header is sent as given. The temporary merged
header slice is freed before `connect` returns.

Validation: the response status must be 2xx (`.Bad_Status` otherwise).
Unless `accept_any_content_type` is set, the first `Content-Type` header
must have media type `text/event-stream` case-insensitively, ignoring
`; parameters` such as `; charset=utf-8` (`.Invalid_Content_Type`
otherwise). On validation failure, or on any `http.request` error, the
HTTP result is destroyed before returning so sockets never leak.
`Stream.status` holds the response status and `Stream.http_err` holds
the underlying `http.Error` for connect/transport failures.

```odin
s, err := sse.connect("https://example.test/events", sse.Client_Options{
	last_event_id = last_id,
	http_options = http.Options{timeout = -1},
})
if err != .None {
	return
}
defer sse.stream_close(&s)

for {
	ev: sse.Event
	ok, err := sse.stream_next(&s, &ev)
	if !ok {
		if err == sse.Error.Eof {
			break // clean end of stream
		}
		return err
	}
	// use ev (borrowed until the next stream_next or stream_close)
}
```

POST JSON streaming request; set `Content-Type` in
`http_options.headers` and pass the JSON bytes as `body`:

```odin
body := transmute([]u8)string("{\"stream\":true}")
s, err := sse.connect("http://127.0.0.1:8080/v1/chat", sse.Client_Options{
	method = .POST,
	body = body,
	http_options = http.Options{
		headers = []http.Header{{name = "Content-Type", value = "application/json"}},
	},
})
defer sse.stream_close(&s)
```

`stream_next(s, out) -> (ok, err)` feeds `http.body_next` chunks into
the parser and returns one complete event at a time. `out` borrows
stream/parser storage until the next `stream_next` or `stream_close`.
Clean end of stream returns `(false, .Eof)`; transport/HTTP failures
return `(false, .Http_Error)` (or `.Out_Of_Memory`) and store the
underlying error in `s.http_err`; parser limit errors return their
`.Line_Too_Long` / `.Event_Too_Large` code. `stream_last_event_id` and
`stream_retry_ms` expose the parser's persistent state.
`stream_close` destroys the HTTP result and parser and is idempotent;
`stream_next` on a closed stream returns `.Closed`.

### Timeouts and SSE keep-alive

`onaz:net/http` treats `http.Options.timeout == 0` as its 30-second
default for connect/read/write socket windows; `connect` preserves the
caller's `http_options.timeout` exactly as given. For an infinite idle
SSE stream where the server stays silent, set a negative timeout (for
example `timeout = -1`) to disable the socket windows. For servers that
send periodic comment keep-alives, a finite timeout can be used to detect
a stalled connection; a timeout surfaces from `stream_next` as
`.Http_Error` with the underlying `http_err` recorded.

## Errors

`Error` is a plain enum: `None`, `Invalid_Argument`, `Line_Too_Long`,
`Event_Too_Large`, `Out_Of_Memory`, `Invalid_Content_Type`,
`Bad_Status`, `Http_Error`, `Closed`, `Eof`.
