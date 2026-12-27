# onaz:ono/realtime

Typed events over the WebSocket routes of `onaz:ono`. An event handler gets one
decoded value, a question handler gets one decoded value and its return value
answers the question. This package is the first realtime piece: typed events
and questions only. Topics with history, presence and spaces come later.

A complete small program:

```odin
package main

import "onaz:ono"
import "onaz:ono/realtime"

State :: struct {
	name: string,
}

Conn :: struct {
	moves: int,
}

Move :: struct {
	x: i32,
	y: i32,
}

Moved :: struct {
	x: i32,
	y: i32,
}

Save :: struct {
	text: string,
}

Saved :: struct {
	text: string,
}

opened :: proc(ws: ^ono.Ws(State)) {
	conn := realtime.data(ws, Conn)
	_ = conn
}

closed :: proc(ws: ^ono.Ws(State), code: u16, reason: string) {
	_ = ws
	_ = code
	_ = reason
}

on_move :: proc(ws: ^ono.Ws(State), m: Move) {
	conn := realtime.data(ws, Conn)
	if conn != nil {
		conn.moves += 1
		_ = realtime.emit(ws, "moved", Moved{x = m.x * 2, y = m.y * 2})
	}
}

on_save :: proc(ws: ^ono.Ws(State), m: Save) -> (Saved, realtime.Error) {
	_ = ws
	return Saved{text = m.text}, {}
}

main :: proc() {
	app := ono.app_init(State, State{name = "onaz"})
	defer ono.app_destroy(&app)

	realtime.events(&app, "/live/:id", realtime.Events(State) {
		on = {realtime.on("move", on_move), realtime.ask("save", on_save)},
		open = opened,
		close = closed,
		limit = {messages_per_second = 50, bytes_per_second = 64 * 1024, action = .Close},
	}, ono.Ws_Options{})

	rs, err := ono.start(&app, "127.0.0.1", 8080, loops = 2)
	if err != .None {
		return
	}
	defer ono.stop(&rs)
}
```

## Messages

Every client message is one JSON object. Key order does not matter, and extra
envelope fields are ignored.

| Sent by client | Meaning | Server send |
| --- | --- | --- |
| `{"event":"move","data":{...}}` | Event for an `on` handler. | None, unless the handler sends something. |
| `{"id":7,"event":"save","data":{...}}` | Question for an `ask` handler. | `{"id":7,"data":{...}}` on success. |
| `{"id":"abc","event":"save","data":{...}}` | Question with a string id. | The same id, unchanged. |
| (bad input, no valid id) | Unknown event, bad JSON, wrong types, and the other failures below. | `{"event":"error","error":{"code":"...","message":"..."}}` |
| (bad input, valid id) | The same failures for a question. | `{"id":7,"error":{"code":"...","message":"..."}}` |

Rules of the format:

- `id` is a number whose value is an integer in `[-2^53, 2^53]`, or a string of
  at most 64 bytes. It is sent back unchanged.
- `event` is a non-empty string. `data` is required and is decoded once into
  the handler type with `onaz:encoding/njson`, in memory reused per message.
- A question (with `id`) to an `on` handler gets a `not_a_question` error
  answer, and the handler does not run. An event (without `id`) to an `ask`
  handler gets a `missing_id` error event, and the handler does not run.
- Error codes: `bad_json`, `bad_envelope`, `invalid_id`, `unknown_event`,
  `bad_data`, `not_a_question`, `missing_id`, `too_many_questions`, `internal`,
  plus the code of a handler error or of a check proc. Error texts are fixed
  strings of this package: client text is never repeated in them.
- A bad message never closes the connection by itself and never crashes the
  handler. Only a `Close` rate limit closes it (with code 1008).
- Binary messages are not events: they get a `bad_json` error event.

## Settings

`realtime.events(&app, pattern, cfg, opts, ..middleware)` registers the route
like `ono.ws`: the middleware chain runs first, and `opts` is `ono.Ws_Options`.

| Field of `Events(State)` | Default | Meaning |
| --- | --- | --- |
| `on` | required | Handlers from `on`, `on_checked`, `ask`, `ask_checked`. At least one is needed. |
| `open` | nil | Runs once after the handshake, like `ono.ws`. |
| `close` | nil | Runs once for each open, with the close code and reason. |
| `drain` | nil | Runs when backpressure drains, like `ono.ws`. |
| `limit` | zero | Incoming token bucket per connection. Zero fields mean no limit. |
| `max_open_questions` | 64 | Most questions of one connection waiting for a late answer. |

| Field of `limit` | Meaning |
| --- | --- |
| `messages_per_second` | Token bucket capacity and refill per second; one token per message. |
| `bytes_per_second` | Token bucket capacity and refill per second; one token per message byte. |
| `action` | `.Close` closes with 1008 when a bucket is empty; `.Drop` ignores the message. |

Wrong settings are startup errors in `ono.app_error`, like every other route:
no handler, a handler with an empty or duplicate name, a nil handler, a
negative limit, or `max_open_questions` outside `0..1024`.

## Sending

```odin
// To this connection only (loop thread, for example inside a handler):
_ = realtime.emit(ws, "moved", Moved{x = 1, y = 2})

// To every subscriber of a topic on all loops; the envelope is encoded once.
ok := realtime.publish(&app, "scores", "point", Point{player = "ada", score = 3})
```

Subscribers join a topic with `ono.ws_join(ws, topic)` in `open`, for example.

## Deferred answers

Inside an `ask` handler, `realtime.answer_later(ws)` takes the answer of the
question out of the handler return value. The handler return is then ignored.
The returned `Answer` may be copied and used from any thread while the app
lives. It succeeds once; after the connection closes it is stale and returns
false. A connection holds at most `max_open_questions` deferred answers.

```odin
on_save_slow :: proc(ws: ^ono.Ws(State), m: Save) -> (Saved, realtime.Error) {
	answer, ok := realtime.answer_later(ws)
	if !ok {
		return Saved{}, realtime.Error{code = "busy", message = "too many questions"}
	}
	// Keep answer with the job. From a thread:
	// ok2 := realtime.answer(answer, Saved{text = m.text})
	// or: ok2 := realtime.answer_error(answer, "failed", "could not save")
	_ = ok
	return Saved{}, {}
}
```

## Per-connection data

`realtime.data(ws, Conn)` returns the own data of the connection: zero at
first use, the same pointer on later calls, and freed with the connection.
Use one type per connection; a call with another type returns nil. Call it on
the loop thread, in `open`, in handlers and in `close`. The `ws.data` field of
`ono` is left untouched and may still be used as before.

## Checked handlers

`on_checked` and `ask_checked` take a check proc `proc(v: ^T) -> realtime.Error`
besides the handler. The check runs after decoding and before the handler.
A zero `Error` accepts the value; any other error refuses it: the handler does
not run, and the client gets that code and message as an error answer or error
event. A check can use the same `onaz:valo` fields that `ono.valid_json`
accepts for JSON bodies, run with `valo.validate` on the decoded value.
