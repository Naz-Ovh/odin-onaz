# onaz:ono/realtime

Typed events over the WebSocket routes of `onaz:ono`, with topics that keep
history and rules for slow readers, direct messages to one user on every
connection, presence for topics, and spaces with their own state. An event
handler gets one decoded value, a question handler gets one decoded value and
its return value answers the question.

## Programs

Six small programs in `examples/realtime` show each feature with a browser page.
Each `main.odin` is under 150 lines, and each page is one file with no build step.

| What do you want to build | What you use | Program |
| --- | --- | --- |
| Chat rooms with history and who is online | Topic with history and presence | `examples/realtime/chat` |
| A multiplayer game with a server tick | Space with `tick`, position in `member_data` | `examples/realtime/game` |
| A shared whiteboard | Space with binary messages | `examples/realtime/whiteboard` |
| Live prices for many symbols | Topic `.Newest` with keys | `examples/realtime/prices` |
| A note to one user on every tab | `identify`, `publish_user`, HTTP POST `/notify` | `examples/realtime/notifications` |
| Questions with late answers and limits | `ask`, `answer_later`, limits | `examples/realtime/questions` |

A complete small program:

```odin
package main

import "core:fmt"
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

	if err := ono.listen(&app, "127.0.0.1", 8080, loops = 2); err != .None {
		fmt.eprintln("server stopped:", err)
	}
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
| `max_user_connections` | 0 | Most open connections of one user on all loops. 0 is no limit. |

| Field of `limit` | Meaning |
| --- | --- |
| `messages_per_second` | Token bucket capacity and refill per second; one token per message. |
| `bytes_per_second` | Token bucket capacity and refill per second; one token per message byte. |
| `action` | `.Close` closes with 1008 when a bucket is empty; `.Drop` ignores the message. |

Wrong settings are startup errors in `ono.app_error`, like every other route:
no handler, a handler with an empty or duplicate name, a nil handler, a
negative limit, a negative `max_user_connections`, or `max_open_questions`
outside `0..1024`.

## Sending

```odin
// To this connection only (loop thread, for example inside a handler):
_ = realtime.emit(ws, "moved", Moved{x = 1, y = 2})

// To every subscriber of a topic on all loops; the envelope is encoded once.
ok := realtime.publish(&app, "scores", "point", Point{player = "ada", score = 3})

// Inside a handler the connection (or an HTTP context) names the app itself:
ok2 := realtime.publish(ws, "scores", "point", Point{player = "ada", score = 4})
```

Subscribers join a topic with `ono.ws_join(ws, topic)` in `open`, for example.
A topic with a rule joins with `realtime.join` instead: see Topics below.

## Topics

`realtime.topic(&app, pattern, cfg)` gives one topic pattern its own rules.
A pattern is an exact topic name or a prefix ending in `/*`. A topic name
matches an exact pattern first, then the longest wildcard prefix. Patterns
registered on a mounted app count for the whole app tree, as its routes do;
the same pattern registered in two apps of one tree is a startup error.
Without a pattern, `join`, `leave` and `publish` behave exactly as before
this section.

| Field of `Topic` | Default | Meaning |
| --- | --- | --- |
| `history` | 0 | Messages kept per topic for a replay. 0 keeps none. |
| `recent` | 0 | Newest kept messages a join without `since` gets right after joining (and after a reset). 0 keeps none. More than `history` is a startup error. |
| `history_bytes` | 64 KiB | Byte limit of the kept messages of one topic. |
| `history_seconds` | 0 | Age limit of kept messages in seconds. 0 is no age limit. |
| `slow` | `.Close` | What a member whose output waits gets: `.Close`, `.Drop` or `.Newest`. |
| `max_topics` | 10000 | Topics kept alive at once for this pattern. |
| `max_members` | 0 | Members of one topic. 0 is no limit. |
| `keep_seconds` | 0 | How long an empty topic stays. 0 uses `history_seconds`, else 60. |
| `presence` | false | Turn on presence for the topic: who is here, with what value. |
| `presence_ms` | 50 | Flush period of presence changes in milliseconds. |
| `max_me_bytes` | 1024 | Largest encoded presence value of one member in bytes. |
| `presence_max` | 1000 | Most members a full list may name; over it only the count goes out. |

`join(ws, topic, since)` returns `Joined`, `Joined_Gap`, `Full`, `Invalid`,
`Closed` or `Unavailable`. `leave(ws, topic)` returns whether the connection
was a member. `publish(first, topic, event, value, key)` takes the app, a
handler connection or an HTTP context as its first argument, and gains the
optional key. Wrong patterns and settings are startup errors in
`ono.app_error`, like every other route.

On a ruled topic every message carries a sequence number. One number only
grows, and it stays below 2^53, so JavaScript numbers hold it exactly. A new
topic starts at the wall clock in microseconds — at least one more than any
number this app gave before to a topic that ended — then it counts up by one
per message. There is no epoch part.

```json
{"event":"tick","topic":"prices/AAPL","seq":12,"data":{...}}
```

`join(ws, topic, 9)` replays the kept messages after 9 in order, then live
messages follow: none twice, none missing. When the next needed message is
not kept any more, the join reports `Joined_Gap` and the client first gets:

```json
{"event":"reset","topic":"prices/AAPL","seq":12}
```

`seq` in a reset is the newest sequence of the topic. The client clears its
state, then the newest `recent` kept messages follow as normal messages with
their sequences, and live messages continue from there. A `since` is known
only when it equals the newest sequence or lies in the kept history;
everything else — older, newer, or from before a restart of the server — is a
gap with a reset. A join without `since` gets the same newest `recent`
messages right after joining, then live ones: none twice, none missing. On a
`.Newest` topic only the newest message of each key counts for `recent`.

The `slow` rule applies per member when its socket output waits:

| Rule | What the slow member gets |
| --- | --- |
| `.Close` | The connection is closed with code 1013, as the plain send limit does. |
| `.Drop` | Nothing for the waiting messages. When it can read again, one `{"event":"missed","topic":"...","count":n,"seq":last}`. |
| `.Newest` | Only the newest message of each `key` waits (one slot for the whole topic without a key), sent in sequence order when it can read again. At most 64 keys wait per member; an evicted key counts in the `missed` notice. |

Only a member that waits at that moment keeps state. Kept messages are
shared frames held by reference count, so a slow member shares the one
encoding of a message with the topic history and the other members.

After a reconnect, the client joins with the last sequence it handled:

```js
let seq = 0;
function onMessage(text) {
  const m = JSON.parse(text);
  if (m.event === "reset") { seq = m.seq; clearState(); return; } // The recent messages follow.
  if (m.event === "missed") { seq = m.seq; loadStateAgain(); return; }
  if (m.seq !== undefined) seq = m.seq;
  handle(m);
}
function reconnect() {
  const ws = new WebSocket("wss://example.test/live/1");
  ws.onopen = () => ws.send(JSON.stringify({event: "join", data: {topic: "prices/AAPL", since: seq}}));
  ws.onmessage = (e) => onMessage(e.data);
}
```

Here `join` is a handler of the route that calls `realtime.join(ws, topic, since)`.
One example: live prices, where only the newest value of each symbol waits.

```odin
package main

import "core:fmt"
import "onaz:ono"
import "onaz:ono/realtime"

State :: struct {}

app: ono.App(State)

Price :: struct {
	at:    i64,
	cents: i64,
}

opened :: proc(ws: ^ono.Ws(State)) {
	_ = realtime.join(ws, "prices/AAPL")
}

// One encoding for all members; the newest AAPL price waits for a slow one.
tick :: proc(ws: ^ono.Ws(State), p: Price) {
	if !realtime.publish(&app, "prices/AAPL", "tick", p, "AAPL") {
		fmt.eprintln("a loop refused the price")
	}
}

main :: proc() {
	app = ono.app_init(State, State{})
	defer ono.app_destroy(&app)

	realtime.topic(&app, "prices/*", realtime.Topic{
		history = 100,
		slow = .Newest,
	})
	realtime.events(&app, "/live/:id", realtime.Events(State) {
		on = {realtime.on("tick", tick)},
		open = opened,
	})

	if err := ono.listen(&app, "127.0.0.1", 8080, loops = 2); err != .None {
		fmt.eprintln("server stopped:", err)
	}
}
```

## Spaces

A space is one running game, whiteboard or document at one path: `/game/7`
is one space, `/game/8` another. The first member's loop owns the space; every
callback except `enter` runs there, never two of one space at once and never
one inside another. Messages of members on other loops are batched per turn,
and one send to all members encodes once for every loop. `sp.state` is the
state of the space, `sp.app` the state of the app, and `sp.members` the array
of its members: write `for m in sp.members { ... }` in a callback. `sp` and
its members must not be kept after a callback returns.

| Field of `Space(State, Game)` | Default | Meaning |
| --- | --- | --- |
| `enter` | nil: everybody | Runs on the member's own loop before it joins: login check and `identify`. False closes with 1008. |
| `start` | nil: true | Runs for the first member on zero state; false closes it with 1013. It runs on the loop, so begin slow work outside it and return at once. |
| `open` | nil: true | Runs for one joining member. False closes it with 1008. |
| `on` | with `bytes` or `tick` | Typed handlers from `space_on`, like `on`. |
| `bytes` | nil | Binary messages, as `proc(sp, m, data)`. |
| `close` | nil | Runs once for a member that joined and leaves. |
| `tick` | nil | Runs at `tick_ms` for every space of the route with members, with the time since the last tick. |
| `stop` | nil | The last call of a started space: hand a copy of the state away to save it outside the loop. |
| `tick_ms` | 50 | Tick rate in milliseconds. One timer per route and loop drives every space. |
| `idle_seconds` | 30 | How long an empty space keeps its state for a returning member. |
| `max_spaces` | 10000 | Spaces alive at once for this route. More closes with 1013. |
| `max_members` | 1000 | Members of one space. More closes with 1008. |
| `slow` | `.Close` | What a member whose output waits more than the route `max_waiting` gets: 1013 close, or the message skipped with `.Drop`. `.Newest` is a startup error. |
| `limit` | zero | Incoming token bucket per connection (messages and bytes per second), like at `events`. |
| `max_user_connections` | 0 | Most open connections of one user on all loops (only connections that call `identify` in `enter` count). 0 is no limit. |

`space_send_all(sp, event, value, except_id)` and `space_send(sp, m, event,
value)` send typed events; the `*_bytes` forms send binary. Their last
argument `skippable = true` makes a slow member miss just this message,
whatever the route `slow` rule says, and a refused skippable message closes
nobody. `space_kick(sp,
m, code, reason)` closes one member, `space_end(sp)` ends the space (1001 for
every member, then `stop`). Sends, kick and end run on the owner loop only
and return false at once on any other thread; other threads use `space_call`.
`member_data(m, T)` is per-member data like `data` for connections.
`space_call(&app, "/game/7", run, data)` runs `run(sp, data)` once on the
owner loop from any thread and returns false without calling it when no such
space exists; when the space ended before the run, `sp` is nil. Wrong settings
are startup errors in `ono.app_error`.

A game: ticks broadcast the newest position, and a slow member just skips
the frames it cannot read, because the next tick is newer.

```odin
package main

import "core:fmt"
import "core:time"
import "onaz:ono"
import "onaz:ono/realtime"

State :: struct {}

Game :: struct {
	players: [64]Player,
}

Player :: struct {
	id: u64,
	x:  i32,
	y:  i32,
}

Pos :: struct {
	x, y:   f32,
	dx, dy: i32,
}

Move :: struct {
	dx: i32,
	dy: i32,
}

Players :: struct {
	you:     u64,
	players: []Player,
}

// fill_players copies the positions of all members into the scratch list.
fill_players :: proc(sp: ^realtime.Live_Space(State, Game)) -> []Player {
	n := 0
	for m in sp.members {
		pos := realtime.member_data(m, Pos)
		if pos == nil {
			continue
		}
		sp.state.players[n] = Player{id = m.id, x = i32(pos.x), y = i32(pos.y)}
		n += 1
	}
	return sp.state.players[:n]
}

// opened spawns the member on a grid and tells it its own id in a players message.
opened :: proc(sp: ^realtime.Live_Space(State, Game), m: ^realtime.Space_Member(State, Game)) -> bool {
	pos := realtime.member_data(m, Pos)
	if pos == nil {
		return false
	}
	slot := 0
	for other, i in sp.members {
		if other == m {
			slot = i
			break
		}
	}
	pos.x = f32(60 + (slot % 8) * 70)
	pos.y = 200
	_ = realtime.space_send(sp, m, "players", Players{you = m.id, players = fill_players(sp)})
	return true
}

// moved stores the clamped direction of one member; the tick does the moving.
moved :: proc(sp: ^realtime.Live_Space(State, Game), m: ^realtime.Space_Member(State, Game), v: Move) {
	_ = sp
	pos := realtime.member_data(m, Pos)
	if pos == nil {
		return
	}
	pos.dx = clamp(v.dx, -1, 1)
	pos.dy = clamp(v.dy, -1, 1)
}

// tick moves every dot by its direction and sends all positions in one message.
tick :: proc(sp: ^realtime.Live_Space(State, Game), dt: time.Duration) {
	secs := f32(time.duration_seconds(dt))
	for m in sp.members {
		pos := realtime.member_data(m, Pos)
		if pos == nil {
			continue
		}
		pos.x = clamp(pos.x + f32(pos.dx) * 140 * secs, 0, 640)
		pos.y = clamp(pos.y + f32(pos.dy) * 140 * secs, 0, 400)
	}
	_ = realtime.space_send_all(sp, "players", Players{players = fill_players(sp)})
}

main :: proc() {
	app := ono.app_init(State, State{})
	defer ono.app_destroy(&app)

	realtime.space(&app, "/game/:id", realtime.Space(State, Game){
		open        = opened,
		on          = {realtime.space_on("move", moved)},
		tick        = tick,
		tick_ms     = 50,
		max_members = 64,
		slow        = .Drop,
	}, ono.Ws_Options{max_waiting = 4 * 1024 * 1024})

	if err := ono.listen(&app, "127.0.0.1", 8080, loops = 2); err != .None {
		fmt.eprintln("server stopped:", err)
	}
}
```

A shared document: the default `.Close` rule, because a member that cannot
keep up must reconnect and load the whole state again instead of missing
edits. `start` and `stop` run on the loop, so both hand their work to a
one-thread pool with a small queue: `start` begins the load, `space_call`
brings the result back (members that came earlier get the state with that
broadcast, and `open` sends it to later members), and `stop` queues a copy
to be saved. `stop` runs while the server still runs, so its save is queued
before `listen` returns; the deferred `pool_destroy` then waits for that
last save, and only then is the program done.

```odin
package main

import "base:runtime"
import "core:fmt"
import "core:strings"
import "onaz:ono"
import "onaz:ono/realtime"
import pool "onaz:task/work_pool"

State :: struct {}
app: ono.App(State)
doc_pool: pool.Pool // One thread for loads and saves, so they stay in order.

Doc :: struct {
	text:   string,
	loaded: bool,
}
Edit :: struct { text: string }

// Job is one load or save for the pool; its strings are owned by the job.
Job :: struct {
	work: pool.Work,
	load: bool,
	path: string,
	text: string,
}

// All document strings use the default allocator, so any thread may free them.
// run_job reads or writes one document on a pool thread; a load returns by space_call.
run_job :: proc(w: ^pool.Work) {
	job := cast(^Job)w.data
	if job.load {
		job.text, _ = strings.clone(load_document(job.path), runtime.heap_allocator())
		if !realtime.space_call(&app, job.path, loaded, rawptr(job)) {
			delete(job.text, runtime.heap_allocator())
			delete(job.path, runtime.heap_allocator())
			free(job, runtime.heap_allocator())
		}
		return
	}
	save_document(job.text)
	delete(job.text, runtime.heap_allocator())
	free(job, runtime.heap_allocator())
}

// loaded runs on the owner loop with the loaded text and gives it to everybody.
loaded :: proc(sp: ^realtime.Live_Space(State, Doc), data: rawptr) {
	job := cast(^Job)data
	text := job.text
	delete(job.path, runtime.heap_allocator())
	free(job, runtime.heap_allocator())
	if sp == nil || sp.state.loaded {
		delete(text, runtime.heap_allocator())
		return
	}
	delete(sp.state.text, runtime.heap_allocator())
	sp.state.text = text
	sp.state.loaded = true
	_ = realtime.space_send_all(sp, "edited", Edit{text = sp.state.text})
}

load_document :: proc(_path: string) -> string { return "" } // Your blocking read, on the pool thread.
save_document :: proc(_text: string) {} // Your blocking write, on the pool thread.

// submit queues one job on the pool; false when the pool refuses it.
submit :: proc(job: ^Job) -> bool {
	job.work = {run = run_job, data = job}
	return pool.pool_submit(&doc_pool, &job.work) == .None
}

// started begins the load on the pool and returns at once; false refuses the space.
started :: proc(sp: ^realtime.Live_Space(State, Doc)) -> bool {
	id, _ := realtime.space_param(sp, "id")
	path, perr := strings.concatenate({"/doc/", id}, runtime.heap_allocator())
	if perr != nil {
		return false
	}
	job := new(Job, runtime.heap_allocator())
	job^ = Job{load = true, path = path}
	if !submit(job) {
		delete(path, runtime.heap_allocator())
		free(job, runtime.heap_allocator())
		return false
	}
	return true
}

// opened sends the loaded document to a member that joins after the load.
opened :: proc(sp: ^realtime.Live_Space(State, Doc), m: ^realtime.Space_Member(State, Doc)) -> bool {
	if sp.state.loaded {
		_ = realtime.space_send(sp, m, "edited", Edit{text = sp.state.text})
	}
	return true
}

// edited takes one whole document text; before the load it is refused with an event.
edited :: proc(sp: ^realtime.Live_Space(State, Doc), m: ^realtime.Space_Member(State, Doc), v: Edit) {
	if !sp.state.loaded {
		_ = realtime.space_send(sp, m, "error", Edit{text = "document not loaded yet"})
		return
	}
	text, terr := strings.clone(v.text, runtime.heap_allocator())
	if terr != nil {
		_ = realtime.space_send(sp, m, "error", Edit{text = "out of memory"})
		return
	}
	delete(sp.state.text, runtime.heap_allocator())
	sp.state.text = text
	_ = realtime.space_send_all(sp, "edited", Edit{text = text}, m.id)
}

// stopped queues a copy of the document for the pool, then frees the state's text.
stopped :: proc(sp: ^realtime.Live_Space(State, Doc)) {
	text, terr := strings.clone(sp.state.text, runtime.heap_allocator())
	if terr != nil {
		fmt.eprintln("document save skipped: out of memory")
		delete(sp.state.text, runtime.heap_allocator())
		sp.state.text = ""
		return
	}
	job := new(Job, runtime.heap_allocator())
	job^ = Job{text = text}
	if !submit(job) {
		fmt.eprintln("document save skipped: pool refused it")
		delete(text, runtime.heap_allocator())
		free(job, runtime.heap_allocator())
	}
	delete(sp.state.text, runtime.heap_allocator())
	sp.state.text = ""
}

main :: proc() {
	app = ono.app_init(State, State{})
	defer ono.app_destroy(&app)
	if pool.pool_init(&doc_pool, {max_threads = 1, max_waiting = 8}) != .None {
		fmt.eprintln("work pool did not start")
		return
	}
	defer pool.pool_destroy(&doc_pool) // Waits for the last queued save after listen returns.

	realtime.space(&app, "/doc/:id", realtime.Space(State, Doc){
		start = started,
		open  = opened,
		on    = {realtime.space_on("edit", edited)},
		stop  = stopped,
	})

	if err := ono.listen(&app, "127.0.0.1", 8080, loops = 2); err != .None {
		fmt.eprintln("server stopped:", err)
	}
}
```

## Users

`realtime.identify(ws, user_id)` marks a connection as one connection of a
user. The id is 1 to 128 bytes of text; identifying again with another id
replaces the old one, and a failed identify keeps it. `realtime.user(ws)`
returns the current id, or an empty string. Both run on the loop thread:
`identify` in `open`, in handlers and in `drain`, `user` also in `close`. A route that never identifies allocates
nothing for users.

```odin
// From any thread: every connection of the user on all loops gets the event,
// encoded once. False when nobody is connected or a loop queue is full.
ok := realtime.publish_user(&app, "alice", "note", Note{text = "hello"})
n := realtime.online(&app, "alice") // Open connections of the user now.
```

When a connection's socket output waits too long, a user message to it is
dropped, exactly like a direct send to that connection. Other connections of
the user still get it.

A complete small program. The user comes from the URL here; a real server takes
it from a checked session or token, because anybody can write any URL:

```odin
package main

import "core:fmt"
import "onaz:ono"
import "onaz:ono/realtime"

State :: struct {}

app: ono.App(State)

Note :: struct {
	text: string,
}

opened :: proc(ws: ^ono.Ws(State)) {
	id, ok := ono.ws_param(ws, "id")
	if !ok || !realtime.identify(ws, id) {
		ono.ws_close(ws, 1008, "no user or too many connections")
	}
}

// A note goes to every open connection of the same user, on every device.
note :: proc(ws: ^ono.Ws(State), n: Note) {
	if !realtime.publish_user(&app, realtime.user(ws), "note", n) {
		fmt.eprintln("a loop refused the note")
	}
}

main :: proc() {
	app = ono.app_init(State, State{})
	defer ono.app_destroy(&app)

	realtime.events(&app, "/live/:id", realtime.Events(State) {
		on                   = {realtime.on("note", note)},
		open                 = opened,
		max_user_connections = 4,
	})

	if err := ono.listen(&app, "127.0.0.1", 8080, loops = 2); err != .None {
		fmt.eprintln("server stopped:", err)
	}
}
```

## Presence

A topic with `presence = true` keeps one presence record per member: a number
id of the topic (from 1 up, never used twice while the topic stays alive), the
identified user of the connection, and one free value `me`, encoded as JSON
once. The value of a member is gone when it leaves.

```odin
// A member joins with a value, and changes it later; both run on its loop.
_ = realtime.join_as(ws, "room/7", Me{name = "ada"}, since)
ok := realtime.set_me(ws, "room/7", Me{name = "ada2"}) // false: not a member, or too large

// From any thread, over all loops, in id order. members_destroy frees the result.
list := realtime.members(&app, "room/7", context.allocator)
defer realtime.members_destroy(list, context.allocator)
for m in list {
	fmt.printfln("%d %s %s", m.id, m.user, m.me)
}
```

`join_as` works like `join`, with the same results; a value over
`max_me_bytes` refuses a new join with `Invalid`. A plain `join` on a presence
topic is a member with `me` null. Identifying again refreshes the user of the
member at once. A topic without presence ignores the value, and `set_me`
answers false there.

Every member gets these frames, in this order per connection:

| Server sends | Meaning |
| --- | --- |
| `{"event":"you","topic":"room/7","data":{"id":1}}` | Right after the join: the own id. |
| `{"event":"members","topic":"room/7","data":[{"id":1,"user":"ada","me":{...}}]}` | The whole list, itself included. |
| `{"event":"presence","topic":"room/7","data":{"joined":[...],"changed":[...],"left":[2]}}` | What changed since the last list or presence frame. |

Changes are coalesced into one flush per `presence_ms`, so a burst of joins
costs one list, not one per join. Joined and left inside one period is not
mentioned; joined and changed appears only in `joined`, with the new value.
With more than `presence_max` members only
`{"event":"presence","topic":"room/7","data":{"count":4}}` goes out; when the
topic shrinks to the limit again, everybody gets a list. A member that could
not take a presence frame because it was slow gets the list at the next flush
instead, so its state always catches up whole. Presence frames keep their
order with the topic messages of the topic on each loop.

A complete small program. The user comes from the URL here; a real server takes
it from a checked session or token, because anybody can write any URL:

```odin
package main

import "core:fmt"
import "onaz:ono"
import "onaz:ono/realtime"

State :: struct {}

app: ono.App(State)

Me :: struct {
	name: string,
}

opened :: proc(ws: ^ono.Ws(State)) {
	id, ok := ono.ws_param(ws, "id")
	if !ok {
		ono.ws_close(ws, 1008, "no id")
		return
	}
	_ = realtime.identify(ws, id)
	_ = realtime.join_as(ws, "room/general", Me{name = id})
}

set_name :: proc(ws: ^ono.Ws(State), n: Me) {
	if realtime.set_me(ws, "room/general", n) {
		_ = realtime.emit(ws, "named", n)
	}
}

main :: proc() {
	app = ono.app_init(State, State{})
	defer ono.app_destroy(&app)

	realtime.topic(&app, "room/*", realtime.Topic{presence = true})
	realtime.events(&app, "/live/:id", realtime.Events(State) {
		on = {realtime.on("set_name", set_name)},
		open = opened,
	}, ono.Ws_Options{max_waiting = 4 * 1024 * 1024})

	if err := ono.listen(&app, "127.0.0.1", 8080, loops = 2); err != .None {
		fmt.eprintln("server stopped:", err)
	}
}
```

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
