package realtime

import "core:mem"
import "core:sync"
import "core:time"
import "onaz:ono"

// Route is the prepared data of one realtime route. It lives in the prepare arena of its app.
@(private)
Route :: struct($S: typeid) {
	prep_alloc:    mem.Allocator,
	heap_alloc:    mem.Allocator,
	deferred:      Deferred_Core,
	open:          proc(ws: ^ono.Ws(S)),
	close:         proc(ws: ^ono.Ws(S), code: u16, reason: string),
	drain:         proc(ws: ^ono.Ws(S)),
	limit:         Limit,
	max_questions: int,
	max_user_conns: int,
	max_name_len:  int,
	entries:       []Handler(S),
	table:         []Hash_Entry,
}

// Hash_Entry is one slot of the event name table built at startup.
@(private)
Hash_Entry :: struct {
	name:  string,
	index: i32,
}

// Bucket is the incoming token bucket of one connection, refilled from the clock without a timer.
@(private)
Bucket :: struct {
	msg_tokens:  f64,
	byte_tokens: f64,
	last_tick:   time.Tick,
}

// Conn_Chain links the open deferred slots of one connection and counts them. It is its own
// struct so the type-erased deferred core can reach it through the owner pointer of a slot:
// answer and answer_error do not know the state type of the route a slot belongs to.
@(private)
Conn_Chain :: struct {
	open_head:  i32,
	open_count: i32,
}

// Conn is the per-connection state of realtime, kept in the aux slot of the connection. A quiet
// connection holds only this: no slots, no bucket without a limit, and no id of a question.
@(private)
Conn :: struct($S: typeid) {
	chain:     Conn_Chain,
	route:     ^Route(S),
	bucket:    ^Bucket,
	user_data: rawptr,
	user_type: typeid,
	current:   ^Pending(S),
	running:   i32, // Callbacks of this connection that run now; its memory stays until they return.
	closed:    bool,
}

// Problem_Kind tells why an envelope could not be used as sent.
@(private)
Problem_Kind :: enum u8 {
	None,
	Bad_Json,
	Bad_Envelope,
}

// Envelope is the parsed head of one client message: id, event index and the raw data bytes.
@(private)
Envelope :: struct {
	problem:      Problem_Kind,
	id:           Id,
	id_present:   bool,
	id_valid:     bool,
	event_index:  int,
	event_ok:     bool,
	data_raw:     []u8,
	data_present: bool,
}

// hash_table_build makes the hash table of event names and reports a duplicate name.
@(private)
hash_table_build :: proc(names: []string, alloc: mem.Allocator) -> (table: []Hash_Entry, max_name_len: int, problem: string) {
	capacity := 8
	for capacity < len(names) * 2 {
		capacity *= 2
	}
	made, err := make([]Hash_Entry, capacity, alloc)
	if err != nil {
		return nil, 0, "out of memory"
	}
	for i in 0 ..< capacity {
		made[i].index = -1
	}
	mask := u64(capacity - 1)
	for name, i in names {
		if len(name) > max_name_len {
			max_name_len = len(name)
		}
		pos := route_hash(name) & mask
		for made[pos].index >= 0 {
			if made[pos].name == name {
				return nil, max_name_len, "two handlers share one event name"
			}
			pos = (pos + 1) & mask
		}
		made[pos] = Hash_Entry{name = name, index = i32(i)}
	}
	return made, max_name_len, ""
}

// route_hash is the FNV-1a hash of an event name.
@(private)
route_hash :: #force_inline proc(name: string) -> u64 {
	h := u64(14695981039346656037)
	for i in 0 ..< len(name) {
		h ~= u64(name[i])
		h *= 1099511628211
	}
	return h
}

// hash_find looks an event name up in a startup table. It allocates nothing.
@(private)
hash_find :: #force_inline proc(table: []Hash_Entry, max_name_len: int, name: string) -> (index: int, ok: bool) {
	if len(table) == 0 || len(name) > max_name_len {
		return -1, false
	}
	mask := u64(len(table) - 1)
	pos := route_hash(name) & mask
	for {
		entry := &table[pos]
		if entry.index < 0 {
			return -1, false
		}
		if entry.name == name {
			return int(entry.index), true
		}
		pos = (pos + 1) & mask
	}
}

// route_open makes the connection state and runs the open callback.
@(private)
route_open :: proc(ws: ^ono.Ws($S)) {
	route := cast(^Route(S))ono.ws_route_data(ws)
	if route == nil {
		return
	}
	conn, err := new(Conn(S), route.heap_alloc)
	if err != nil || conn == nil {
		ono.ws_close(ws, 1011, "out of memory")
		return
	}
	conn^ = Conn(S){route = route, chain = Conn_Chain{open_head = -1}}
	if route.limit.messages_per_second > 0 || route.limit.bytes_per_second > 0 {
		bucket, berr := new(Bucket, route.heap_alloc)
		if berr != nil || bucket == nil {
			free(conn, route.heap_alloc)
			ono.ws_close(ws, 1011, "out of memory")
			return
		}
		bucket_init(bucket, route.limit)
		conn.bucket = bucket
	}
	ono.ws_set_aux(ws, rawptr(conn))
	if route.open != nil {
		conn.running += 1
		route.open(ws)
		conn_leave(conn)
	}
}

// conn_leave ends one callback and frees the state of a connection that closed inside it.
@(private)
conn_leave :: proc(conn: ^Conn($S)) {
	conn.running -= 1
	if conn.closed && conn.running == 0 {
		conn_free(conn)
	}
}

// conn_free releases the state of one closed connection.
@(private)
conn_free :: proc(conn: ^Conn($S)) {
	alloc := conn.route.heap_alloc
	if conn.user_data != nil {
		free(conn.user_data, alloc)
	}
	if conn.bucket != nil {
		free(conn.bucket, alloc)
	}
	free(conn, alloc)
}

// route_close makes open questions stale, runs the close callback, then frees the connection state,
// or leaves that to the callback of this connection that is still running.
@(private)
route_close :: proc(ws: ^ono.Ws($S), code: u16, reason: string) {
	conn := cast(^Conn(S))ono.ws_aux(ws)
	if conn == nil {
		return
	}
	route := conn.route
	deferred_close_conn(&route.deferred, &conn.chain)
	if route.close != nil {
		route.close(ws, code, reason)
	}
	ono.ws_set_aux(ws, nil)
	conn.closed = true
	if conn.running == 0 {
		conn_free(conn)
	}
}

// route_drain runs the drain callback of the route.
@(private)
route_drain :: proc(ws: ^ono.Ws($S)) {
	route := cast(^Route(S))ono.ws_route_data(ws)
	if route != nil && route.drain != nil {
		route.drain(ws)
	}
}

// bucket_init fills both buckets and starts their clock.
@(private)
bucket_init :: proc(bucket: ^Bucket, lim: Limit) {
	if lim.messages_per_second > 0 {
		bucket.msg_tokens = f64(lim.messages_per_second)
	}
	if lim.bytes_per_second > 0 {
		bucket.byte_tokens = f64(lim.bytes_per_second)
	}
	bucket.last_tick = time.tick_now()
}

// bucket_allow refills the buckets from the elapsed time and tells whether one message fits both.
@(private)
bucket_allow :: proc(bucket: ^Bucket, lim: Limit, nbytes: int) -> bool {
	if lim.messages_per_second <= 0 && lim.bytes_per_second <= 0 {
		return true
	}
	now := time.tick_now()
	seconds := f64(time.duration_nanoseconds(time.tick_diff(bucket.last_tick, now))) / 1000000000.0
	bucket.last_tick = now
	if lim.messages_per_second > 0 {
		bucket.msg_tokens = min(bucket.msg_tokens + seconds * f64(lim.messages_per_second), f64(lim.messages_per_second))
	}
	if lim.bytes_per_second > 0 {
		bucket.byte_tokens = min(bucket.byte_tokens + seconds * f64(lim.bytes_per_second), f64(lim.bytes_per_second))
	}
	if lim.messages_per_second > 0 && bucket.msg_tokens < 1.0 {
		return false
	}
	if lim.bytes_per_second > 0 && bucket.byte_tokens < f64(nbytes) {
		return false
	}
	if lim.messages_per_second > 0 {
		bucket.msg_tokens -= 1.0
	}
	if lim.bytes_per_second > 0 {
		bucket.byte_tokens -= f64(nbytes)
	}
	return true
}

// send_error_event sends one fixed error event: it never repeats client text.
@(private)
send_error_event :: proc(ws: ^ono.Ws($S), alloc: mem.Allocator, code, message: string) {
	text, ok := encode_error_event(alloc, code, message)
	if !ok {
		_ = ono.ws_send(ws, `{"event":"error","error":{"code":"internal","message":"out of memory"}}`)
		return
	}
	_ = ono.ws_send(ws, string(text))
}

// send_error_answer sends one fixed error answer for a valid question id.
@(private)
send_error_answer :: proc(ws: ^ono.Ws($S), alloc: mem.Allocator, id: Id, code, message: string) {
	text, ok := encode_error_answer(alloc, id, Error{code = code, message = message})
	if !ok {
		_ = ono.ws_send(ws, `{"event":"error","error":{"code":"internal","message":"out of memory"}}`)
		return
	}
	_ = ono.ws_send(ws, string(text))
}

// route_message handles one whole message and keeps the connection state alive meanwhile.
@(private)
route_message :: proc(ws: ^ono.Ws($S), kind: ono.Ws_Kind, data: []u8) {
	conn := cast(^Conn(S))ono.ws_aux(ws)
	if conn == nil {
		return
	}
	conn.running += 1
	message_handle(ws, conn, kind, data)
	conn_leave(conn)
}

// message_handle applies the rate limit, reads the envelope once and calls one typed handler.
@(private)
message_handle :: proc(ws: ^ono.Ws($S), conn: ^Conn(S), kind: ono.Ws_Kind, data: []u8) {
	route := conn.route
	if conn.bucket != nil && !bucket_allow(conn.bucket, route.limit, len(data)) {
		switch route.limit.action {
		case .Close:
			ono.ws_close(ws, 1008, "rate limited")
		case .Drop:
		}
		return
	}
	alloc := ono.ws_parse_begin(ws)
	if alloc.procedure == nil {
		return
	}
	if kind != .Text {
		send_error_event(ws, alloc, "bad_json", "text messages must be JSON")
		return
	}
	key_scratch: [dynamic]u8
	value_scratch: [dynamic]u8
	key_scratch.allocator = alloc
	value_scratch.allocator = alloc
	env := parse_envelope(route.table, route.max_name_len, data, &key_scratch, &value_scratch)
	if env.problem == .Bad_Json {
		if env.id_present && env.id_valid {
			send_error_answer(ws, alloc, env.id, "bad_json", "invalid JSON")
		} else {
			send_error_event(ws, alloc, "bad_json", "invalid JSON")
		}
		return
	}
	if env.problem == .Bad_Envelope {
		if env.id_present && env.id_valid {
			send_error_answer(ws, alloc, env.id, "bad_envelope", "message must be one object with id, event and data")
		} else {
			send_error_event(ws, alloc, "bad_envelope", "message must be one object with id, event and data")
		}
		return
	}
	if env.id_present && !env.id_valid {
		send_error_event(ws, alloc, "invalid_id", "id must be an integer up to 2^53 or a string up to 64 bytes")
		return
	}
	if !env.event_ok {
		if env.id_present && env.id_valid {
			send_error_answer(ws, alloc, env.id, "bad_envelope", "event must be a non-empty string")
		} else {
			send_error_event(ws, alloc, "bad_envelope", "event must be a non-empty string")
		}
		return
	}
	if env.event_index < 0 {
		if env.id_present && env.id_valid {
			send_error_answer(ws, alloc, env.id, "unknown_event", "unknown event")
		} else {
			send_error_event(ws, alloc, "unknown_event", "unknown event")
		}
		return
	}
	entry := &route.entries[env.event_index]
	if env.id_present {
		route_question(ws, conn, alloc, entry, env)
		return
	}
	route_event(ws, conn, alloc, entry, env)
}

// route_event runs one fire-and-forget handler, or reports the id mismatch and bad data.
@(private)
route_event :: proc(ws: ^ono.Ws($S), conn: ^Conn(S), alloc: mem.Allocator, entry: ^Handler(S), env: Envelope) {
	_ = conn
	if entry.ask {
		send_error_event(ws, alloc, "missing_id", "this event is a question and needs an id")
		return
	}
	if !env.data_present {
		send_error_event(ws, alloc, "bad_data", "data is required")
		return
	}
	call := Call{ws = rawptr(ws), raw = env.data_raw, alloc = alloc, fn = entry.fn, check_fn = entry.check_fn}
	entry.call(&call)
	switch call.fail {
	case .None, .Encode:
	case .Decode:
		send_error_event(ws, alloc, "bad_data", "data has the wrong type or shape")
	case .Validate:
		body := error_body(call.err)
		send_error_event(ws, alloc, body.code, body.message)
	}
}

// route_question runs one question handler and answers it at once, unless the handler took a deferred answer.
@(private)
route_question :: proc(ws: ^ono.Ws($S), conn: ^Conn(S), alloc: mem.Allocator, entry: ^Handler(S), env: Envelope) {
	if !entry.ask {
		send_error_answer(ws, alloc, env.id, "not_a_question", "this event does not answer questions")
		return
	}
	if !env.data_present {
		send_error_answer(ws, alloc, env.id, "bad_data", "data is required")
		return
	}
	// The count is relaxed: updates are serialized by the deferred mutex, and a stale lockless
	// read here only decides whether the handler runs; deferred_take rechecks under that mutex.
	if sync.atomic_load_explicit(&conn.chain.open_count, .Relaxed) >= i32(conn.route.max_questions) {
		send_error_answer(ws, alloc, env.id, "too_many_questions", "too many open questions on this connection")
		return
	}
	pending := Pending(S){id = env.id, handle = ono.ws_handle(ws), slot = -1}
	prev := conn.current
	conn.current = &pending
	call := Call{ws = rawptr(ws), raw = env.data_raw, alloc = alloc, id = env.id, fn = entry.fn, check_fn = entry.check_fn}
	entry.call(&call)
	taken := pending.taken
	conn.current = prev
	if taken {
		return
	}
	switch call.fail {
	case .None:
		if len(call.text) > 0 {
			_ = ono.ws_send(ws, string(call.text))
		} else {
			send_error_answer(ws, alloc, env.id, "internal", "answer could not be encoded")
		}
	case .Decode:
		send_error_answer(ws, alloc, env.id, "bad_data", "data has the wrong type or shape")
	case .Validate:
		body := error_body(call.err)
		send_error_answer(ws, alloc, env.id, body.code, body.message)
	case .Encode:
		send_error_answer(ws, alloc, env.id, "internal", "answer could not be encoded")
	}
}
