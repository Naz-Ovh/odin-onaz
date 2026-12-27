# onaz:ono/middleware/redis_store — shared Redis connection per loop

A small non-blocking Redis/Valkey connection layer for ono middleware.
One `Store` is shared by every server loop, and each loop owns one
`Client` with its own connections. This package only moves commands and
replies. Sessions and idempotency, in later pieces, decide what a failure
means for a request.

The client builds on `onaz:db/redis` async loop connections and on
`onaz:net/loop` timers. No connection is opened until the first command.
Connecting, sending, and reading never block the loop. Commands sent in
one loop turn are encoded into one buffer and go out in one write per
connection. After a failed connection, the next attempt waits 100 ms,
doubling up to 5 s, with a small random part. A client with no commands
has no timer and no socket to wake for.

## Settings

| Field | Meaning | Zero value |
| --- | --- | --- |
| `options` | `redis.Connect_Options`: host, port, username, password, db, resp3. The async driver rejects `use_tls`. | — |
| `prefix` | Put before every key (see "Keys"). | `"ono:"` |
| `connections_per_loop` | Connections kept by one loop client. | `1` (at most 64) |
| `timeout_ms` | Limit for one command, from send to reply. | `1000` |
| `max_waiting` | Commands of one loop that may be waiting or sent. More get `Full`. | `4096` |
| `on_failure` | Read by middleware: `Refuse` or `Go_On` when Redis does not answer. This package only reports results. | `Refuse` |

`Stats` counts accepted commands, lost connections, timed-out commands,
and reconnect attempts. Read it with `stats(&store)` from any thread.
Leave the counter fields alone; users must not write them. The store must
stay at a stable address and must not be copied or changed after clients
are made from it.

## Keys

The caller says exactly which arguments are keys. `command_send` takes
`first_key` (default 1) and `key_count` (default 1): the arguments from
`first_key` for `key_count` places always get the prefix, even a key that
already starts with it. So `EVAL script 1 key arg` uses `first_key = 3`,
`DEL a b` uses `key_count = 2`, and `PING` uses `key_count = 0`. Numbers
outside `args` give a `Bad_Reply` result. Nothing is guessed from the
command name.

## Commands and callbacks

`command_send` only copies the encoded bytes out of `args`; the strings
may be freed after the call returns. Each `Command` is owned by the
caller, must stay in place until its callback runs or it is cancelled,
and costs no heap allocation once the buffers have grown. Bytes of
timed-out or cancelled waiting commands are reclaimed without waiting
for a flush, so the buffer stays bounded by the commands still waiting.
Buffers that a burst made large shrink again. `command_send` returns
false when the command was not taken; then `done` will not run, so the
caller must check the result.

The callback never runs inside `command_send`. It may send a new command,
cancel another command, and reuse or free its own `Command`. For
`Result.Ok` the callback owns the reply and must call
`redis.reply_destroy(reply)`. For every other result the reply is empty,
and destroying it is still safe.

A timed-out or cancelled sent command keeps a discard place in the reply
queue. Its late reply is thrown away and can never reach the next
command, and the place no longer points at the caller's `Command`. When a
connection closes, every sent command on it gets exactly one callback.

Results are `Ok`, `Timeout`, `Closed`, `Full`, and `Bad_Reply`. A server
error reply is `Bad_Reply`; other replies are delivered as `Ok` for the
caller to check. A reply nobody asked for closes that connection. Unsent
commands stay queued across a reconnect until their own time limit. If
unanswered replies pile up to twice `max_waiting` (at least 1024), the
connection is recycled. All client calls run on the client's loop thread.
The password from `options` is never put into an error or a log; this
package logs nothing.

## Example

```odin
import redis "onaz:db/redis"
import rstore "onaz:ono/middleware/redis_store"
import "onaz:net/loop"

store := rstore.Store{
	options = redis.Connect_Options{host = "127.0.0.1", port = 6379},
}

main :: proc() {
	l: loop.Loop
	if loop.loop_init(&l) != .None {
		return
	}
	defer loop.loop_destroy(&l)

	client, ok := rstore.client_create(&store, &l, context.allocator)
	if !ok {
		return
	}
	defer rstore.client_destroy(client)

	done := proc(cmd: ^rstore.Command, result: rstore.Result, reply: ^redis.Owned_Reply, user_data: rawptr) {
		(^bool)(user_data)^ = true
		if result == .Ok {
			if value, err := redis.reply_string(reply.reply); err == .None {
				// Use value here.
				_ = value
			}
		}
		redis.reply_destroy(reply)
	}

	cmd: rstore.Command
	got := false
	if !rstore.command_send(client, &cmd, []string{"GET", "session:42"}, done, &got) {
		return
	}
	for !got {
		_ = loop.loop_run_once(&l, 10)
	}
}
```

`GET session:42` above is sent as the key `ono:session:42` with the
default prefix.
