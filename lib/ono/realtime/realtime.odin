package realtime

import "core:mem"
import "core:strings"
import njson "onaz:encoding/njson"
import "onaz:ono"

// DEFAULT_MAX_OPEN_QUESTIONS is how many questions of one connection may wait for a late answer by default.
@(private)
DEFAULT_MAX_OPEN_QUESTIONS :: 64

// MAX_OPEN_QUESTIONS_LIMIT bounds the max_open_questions setting of one route.
@(private)
MAX_OPEN_QUESTIONS_LIMIT :: 1024

// MAX_EVENT_NAME_BYTES bounds the name of one event at registration.
@(private)
MAX_EVENT_NAME_BYTES :: 1024

// Error is a failure reported to a question: code is a short machine word,
// message is human text. The zero value is success.
Error :: struct {
	code:    string, // Short machine word, such as "busy".
	message: string, // Human text for the same failure.
}

// Limit_Action tells what a rate limit does when a bucket is empty.
// .Close closes the connection with 1008. .Drop ignores the message.
Limit_Action :: enum u8 {
	Close,
	Drop,
}

// Limit is the incoming token bucket of one connection. A zero field means no limit in that dimension.
// Thread: one bucket per connection, read on its loop thread.
// Use: limit = {messages_per_second = 50, bytes_per_second = 64 * 1024, action = .Close}
Limit :: struct {
	messages_per_second: int, // Tokens per second; 0 is no limit.
	bytes_per_second:    int, // Tokens per second; 0 is no limit.
	action:              Limit_Action, // .Close (0) by default.
}

// Events configures one realtime route. on holds the handlers from on, on_checked, ask and ask_checked.
// open and close run like the callbacks of ono.ws. limit is zero for no limit.
// Memory: events() copies the handler names; the struct may stay on the stack.
// Use: realtime.Events(State){on = {realtime.on("move", on_move)}}
Events :: struct($S: typeid) {
	on:                   []Handler(S), // Required; at least one handler.
	open:                 proc(ws: ^ono.Ws(S)),
	close:                proc(ws: ^ono.Ws(S), code: u16, reason: string),
	drain:                proc(ws: ^ono.Ws(S)),
	limit:                Limit,
	max_open_questions:   int, // Open questions per connection. 0 uses 64.
	max_user_connections: int, // Open connections of one user on all loops. 0 is no limit.
}

// Handler is one event or question of a route, made by on, on_checked, ask or ask_checked.
// Build it only with those procs; its fields are set by them.
Handler :: struct($S: typeid) {
	name:     string, // Event name; copied by events().
	ask:      bool, // True for a question handler from ask or ask_checked.
	fn:       rawptr, // The handler proc, set by on or ask.
	check_fn: rawptr, // The check proc, set by on_checked or ask_checked.
	call:     proc(c: ^Call), // Dispatch trampoline, set by on or ask.
}

// Call_Fail tells why a handler call did not run or could not be answered.
@(private)
Call_Fail :: enum u8 {
	None,
	Decode,
	Validate,
	Encode,
}

// Call carries one typed data value from dispatch to a handler trampoline. It is internal: handlers never see it.
@(private)
Call :: struct {
	ws:         rawptr,
	raw:        []u8,
	alloc:      mem.Allocator,
	id:         Id,
	fn:         rawptr,
	check_fn:   rawptr,
	text:       []u8,
	fail:       Call_Fail,
	err:        Error,
}

// error_is_set tells whether an Error code or message is present.
@(private)
error_is_set :: #force_inline proc(e: Error) -> bool {
	return len(e.code) > 0 || len(e.message) > 0
}

// decode_any unmarshals raw into dst with njson and the parse allocator of the message.
@(private)
decode_any :: proc(raw: []u8, dst: any, alloc: mem.Allocator) -> bool {
	return njson.unmarshal_any(raw, dst, njson.UNMARSHAL_DEFAULT, alloc).kind == .None
}

// clone_name copies one event name into alloc.
@(private)
clone_name :: proc(name: string, alloc: mem.Allocator) -> (string, bool) {
	cloned, err := strings.clone(name, alloc)
	return cloned, err == nil
}

// decode_call_value decodes the data of c into v for a trampoline, marking a decode failure.
@(private)
decode_call_value :: #force_inline proc(c: ^Call, v: ^$T) -> bool {
	if !decode_any(c.raw, any{v, typeid_of(T)}, c.alloc) {
		c.fail = .Decode
		return false
	}
	return true
}

// check_call_value runs the check proc of c on v for a checked trampoline, marking a refusal.
@(private)
check_call_value :: #force_inline proc(c: ^Call, v: ^$T) -> bool {
	if c.check_fn != nil {
		chk := cast(proc(v: ^T) -> Error)c.check_fn
		if e := chk(v); error_is_set(e) {
			c.fail = .Validate
			c.err = e
			return false
		}
	}
	return true
}

// encode_call_answer encodes the outcome of an ask handler into the text of c.
@(private)
encode_call_answer :: #force_inline proc(c: ^Call, out: $R, e: Error) {
	if error_is_set(e) {
		text, ok := encode_error_answer(c.alloc, c.id, e)
		if !ok {
			c.fail = .Encode
			return
		}
		c.text = text
		return
	}
	text, ok := encode_answer(c.alloc, c.id, out)
	if !ok {
		c.fail = .Encode
		return
	}
	c.text = text
}

// on registers a fire-and-forget event handler: no answer is sent for it.
// Memory: name is copied at events(). Use: realtime.on("move", on_move)
on :: proc(name: string, handler: proc(ws: ^ono.Ws($S), v: $T)) -> Handler(S) {
	h: Handler(S)
	h.name = name
	h.fn = rawptr(handler)
	h.call = proc(c: ^Call) {
		v: T
		if !decode_call_value(c, &v) {
			return
		}
		fn := cast(proc(ws: ^ono.Ws(S), v: T))c.fn
		fn(cast(^ono.Ws(S))c.ws, v)
	}
	return h
}

// on_checked is on with a check proc: a value the check refuses gets an error event and the handler does not run.
// Memory: name is copied at events(). Use: realtime.on_checked("move", on_move, check_move)
on_checked :: proc(
	name: string,
	handler: proc(ws: ^ono.Ws($S), v: $T),
	check: proc(v: ^T) -> Error,
) -> Handler(S) {
	h: Handler(S)
	h.name = name
	h.fn = rawptr(handler)
	h.check_fn = rawptr(check)
	h.call = proc(c: ^Call) {
		v: T
		if !decode_call_value(c, &v) {
			return
		}
		if !check_call_value(c, &v) {
			return
		}
		fn := cast(proc(ws: ^ono.Ws(S), v: T))c.fn
		fn(cast(^ono.Ws(S))c.ws, v)
	}
	return h
}

// ask registers a question handler: its return value answers the question, or its Error does.
// Memory: name is copied at events(). Use: realtime.ask("save", on_save)
ask :: proc(
	name: string,
	handler: proc(ws: ^ono.Ws($S), v: $T) -> ($R, Error),
) -> Handler(S) {
	h: Handler(S)
	h.name = name
	h.ask = true
	h.fn = rawptr(handler)
	h.call = proc(c: ^Call) {
		v: T
		if !decode_call_value(c, &v) {
			return
		}
		fn := cast(proc(ws: ^ono.Ws(S), v: T) -> (R, Error))c.fn
		out, e := fn(cast(^ono.Ws(S))c.ws, v)
		encode_call_answer(c, out, e)
	}
	return h
}

// ask_checked is ask with a check proc: a value the check refuses gets an error answer and the handler does not run.
// Memory: name is copied at events(). Use: realtime.ask_checked("save", on_save, check_save)
ask_checked :: proc(
	name: string,
	handler: proc(ws: ^ono.Ws($S), v: $T) -> ($R, Error),
	check: proc(v: ^T) -> Error,
) -> Handler(S) {
	h: Handler(S)
	h.name = name
	h.ask = true
	h.fn = rawptr(handler)
	h.check_fn = rawptr(check)
	h.call = proc(c: ^Call) {
		v: T
		if !decode_call_value(c, &v) {
			return
		}
		if !check_call_value(c, &v) {
			return
		}
		fn := cast(proc(ws: ^ono.Ws(S), v: T) -> (R, Error))c.fn
		out, e := fn(cast(^ono.Ws(S))c.ws, v)
		encode_call_answer(c, out, e)
	}
	return h
}

// events registers one realtime route on app at pattern, like ono.ws with typed event handlers.
// Fails: a wrong cfg is noted in ono.app_error; the server then does not start.
// Thread: call before start, like every route registration.
// Use: realtime.events(&app, "/live/:id", cfg, ono.Ws_Options{})
events :: proc(
	a: ^ono.App($S),
	pattern: string,
	cfg: Events(S),
	opts := ono.Ws_Options{},
	mws: ..ono.Middleware(S),
) {
	route, problem := route_prepare(a, pattern, cfg)
	if len(problem) > 0 {
		ono.app_error_note(a, "realtime events", pattern, problem)
		return
	}
	if route == nil {
		ono.app_error_note(a, "realtime events", pattern, "out of memory")
		return
	}
	handlers := ono.Ws_Handlers(S) {
		open      = route_open,
		message   = route_message,
		close     = route_close,
		drain     = route_drain,
		user_data = rawptr(route),
	}
	ono.ws(a, pattern, handlers, opts, ..mws)
}

// emit sends one event with data to one connection.
// Fails: .Invalid for a nil ws or an empty event; other results come from ono.ws_send_json.
// Thread: loop thread of ws, for example in a handler.
// Use: if realtime.emit(ws, "moved", v) != .Sent { return }
emit :: proc(ws: ^ono.Ws($S), event: string, value: $T) -> ono.Ws_Result {
	if ws == nil || len(event) == 0 {
		return .Invalid
	}
	env := Event_Data(T){event = event, data = value}
	return ono.ws_send_json(ws, env)
}

// data returns the own data of one connection, zero at first use and freed with the connection.
// Fails: nil for a nil ws, a second type on the same connection, or out of memory.
// Memory: owned by the connection; freed when it closes.
// Thread: loop thread, in open, handlers and close. Use: conn := realtime.data(ws, Conn)
data :: proc(ws: ^ono.Ws($S), $T: typeid) -> ^T {
	if ono.ws_is_space(ws) {
		prefix := cast(^Space_Member_Prefix)ono.ws_aux(ws)
		if prefix == nil {
			return nil
		}
		if prefix.user_data != nil {
			if prefix.user_type != typeid_of(T) {
				return nil
			}
			return cast(^T)prefix.user_data
		}
		p, err := new(T, prefix.allocator)
		if err != nil || p == nil {
			return nil
		}
		prefix.user_data = rawptr(p)
		prefix.user_type = typeid_of(T)
		return p
	}
	conn := cast(^Conn(S))ono.ws_aux(ws)
	if conn == nil {
		return nil
	}
	if conn.user_data != nil {
		if conn.user_type != typeid_of(T) {
			return nil
		}
		return cast(^T)conn.user_data
	}
	if conn.route == nil {
		return nil
	}
	alloc := conn.route.heap_alloc
	if alloc.procedure == nil {
		return nil
	}
	p, err := new(T, alloc)
	if err != nil || p == nil {
		return nil
	}
	conn.user_data = rawptr(p)
	conn.user_type = typeid_of(T)
	return p
}

// route_prepare checks cfg and builds the route table in the prepare arena of the app.
@(private)
route_prepare :: proc(a: ^ono.App($S), pattern: string, cfg: Events(S)) -> (route: ^Route(S), problem: string) {
	alloc, ok := ono.app_prep_allocator(a, "realtime events", pattern)
	if !ok {
		return nil, "registration closed"
	}
	if len(cfg.on) == 0 {
		return nil, "at least one handler is needed"
	}
	if cfg.limit.messages_per_second < 0 {
		return nil, "messages_per_second cannot be negative"
	}
	if cfg.limit.bytes_per_second < 0 {
		return nil, "bytes_per_second cannot be negative"
	}
	if cfg.max_open_questions < 0 || cfg.max_open_questions > MAX_OPEN_QUESTIONS_LIMIT {
		return nil, "max_open_questions is out of range"
	}
	if cfg.max_user_connections < 0 {
		return nil, "max_user_connections cannot be negative"
	}
	for h in cfg.on {
		if len(h.name) == 0 {
			return nil, "an event name is empty"
		}
		if len(h.name) > MAX_EVENT_NAME_BYTES {
			return nil, "an event name is too long"
		}
		if h.call == nil || h.fn == nil {
			return nil, "an event handler is nil"
		}
	}
	r, err := new(Route(S), alloc)
	if err != nil || r == nil {
		return nil, "out of memory"
	}
	r^ = Route(S) {
		prep_alloc     = alloc,
		open           = cfg.open,
		close          = cfg.close,
		drain          = cfg.drain,
		limit          = cfg.limit,
		max_questions  = cfg.max_open_questions,
		max_user_conns = cfg.max_user_connections,
	}
	if r.max_questions == 0 {
		r.max_questions = DEFAULT_MAX_OPEN_QUESTIONS
	}
	r.heap_alloc = a.allocator
	if r.heap_alloc.procedure == nil {
		r.heap_alloc = context.allocator
	}
	entries, eerr := make([]Handler(S), len(cfg.on), alloc)
	if eerr != nil {
		return nil, "out of memory"
	}
	for h, i in cfg.on {
		cloned, cok := clone_name(h.name, alloc)
		if !cok {
			return nil, "out of memory"
		}
		entries[i] = h
		entries[i].name = cloned
	}
	r.entries = entries
	names, nerr := make([]string, len(entries), alloc)
	if nerr != nil {
		return nil, "out of memory"
	}
	for entry, i in entries {
		names[i] = entry.name
	}
	table, max_name_len, problem2 := hash_table_build(names, alloc)
	if len(problem2) > 0 {
		return nil, problem2
	}
	r.table = table
	r.max_name_len = max_name_len
	r.deferred.prep_alloc = alloc
	r.deferred.blocks = make([dynamic][]Deferred_Slot, 0, 0, alloc)
	r.deferred.free_head = -1
	r.deferred.post = proc(handle: rawptr, text: string) -> bool {
		if handle == nil {
			return false
		}
		h := (cast(^ono.Ws_Handle(S))handle)^
		return ono.ws_post(h, text)
	}
	return r, ""
}
