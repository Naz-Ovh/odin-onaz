package ono

import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"
import njson "onaz:encoding/njson"

// WS_ROOM_DEFAULT_KEEP_SECONDS is how long an empty room stays before a loop sweep frees it.
WS_ROOM_DEFAULT_KEEP_SECONDS :: 60

// WS_ROOM_DEFAULT_MAX_ROOMS bounds the rooms of one app.
WS_ROOM_DEFAULT_MAX_ROOMS :: 10_000

// WS_ROOM_HISTORY_MAX_BYTES bounds the history of one room in bytes; the oldest messages go first.
WS_ROOM_HISTORY_MAX_BYTES :: 64 * 1024

// WS_ROOM_HISTORY_TOTAL_MAX_BYTES bounds the total history bytes of all rooms of one app.
WS_ROOM_HISTORY_TOTAL_MAX_BYTES :: 8 * 1024 * 1024

// Ws_Room configures the easy chat layer over a ws route. topic picks the room name for a
// connection; nil uses its path, so each URL is its own room. join may refuse a member; false
// closes the connection with 1008. message may change or drop each text message. leave runs when
// a member goes. history is the number of last messages a new member gets first; 0 keeps none.
// no_echo keeps the sender from getting its own message back. keep_seconds is how long an empty
// room stays (0 uses the default 60); max_rooms and max_history_bytes (0 uses the app defaults)
// bound the rooms and their total history. A new room opens even when the history budget is full;
// it then keeps no history until budget frees, while its messages are delivered normally.
Ws_Room :: struct($S: typeid) {
	topic:             proc(ws: ^Ws(S)) -> string,
	join:              proc(ws: ^Ws(S)) -> bool,
	message:           proc(ws: ^Ws(S), text: string) -> (out: string, send: bool),
	leave:             proc(ws: ^Ws(S)),
	history:           int,
	no_echo:           bool,
	keep_seconds:      int,
	max_rooms:         int,
	max_history_bytes: int,
}

// Ws_Room_Entry is one kept message of a room.
@(private)
Ws_Room_Entry :: struct {
	seq:  u64,
	text: string,
}

// Ws_Room_Info is one room shared by every loop of an app: its history, sequence and member count.
@(private)
Ws_Room_Info :: struct {
	mutex:             sync.Mutex,
	state:             ^Ws_App,
	topic:             string, // Owned copy; engine topic and map key.
	allocator:         mem.Allocator,
	entries:           [dynamic]Ws_Room_Entry,
	bytes:             int,
	seq:               u64,
	members:           int,
	holders:           int, // Callers between a lookup and the room mutex; guarded by state.rooms_mu.
	flights:           int, // Atomic in-flight publications: Acq_Rel adds at prepare and at the last release, Acquire load in the sweep, so the sweep frees the room only after every released publication has read it.
	history_max:       int,
	keep_seconds:      int,
	max_history_bytes: int,
	empty_since:       time.Tick,
	empty_valid:       bool,
	last_join_seq:     u64, // Atomic: highest sequence covered by a join.
}

// Ws_Room_Route is the prepared room settings of one ws_room route.
@(private)
Ws_Room_Route :: struct($S: typeid) {
	cfg: Ws_Room(S),
}

// Ws_Room_Member is the per-connection room state of ws_room, kept in ws._aux.
@(private)
Ws_Room_Member :: struct {
	room:       ^Ws_Room_Info,
	joined_seq: u64, // Room sequence sent by the history replay; older deliveries skip the member.
}

// Ws_Room_Get is the result of looking up or making a room.
@(private)
Ws_Room_Get :: enum u8 {
	Ok,
	Full,
	Out_Of_Memory,
}

// ws_room registers a complete chat room route over ws. Its handlers subscribe each connection to
// the topic of Ws_Room.topic, replay the history and broadcast each text message to the room.
ws_room :: proc(
	a: ^App($S),
	pattern: string,
	cfg: Ws_Room(S),
	opts := Ws_Options{},
	mws: ..Middleware(S),
) {
	root := app_root(a)
	if root == nil {
		return
	}
	env, ok := prepare_env(root)
	if !ok {
		return
	}
	rr, err := new(Ws_Room_Route(S), env.allocator)
	if err != nil || rr == nil {
		app_note(root, "ws_room", pattern, "out of memory")
		return
	}
	resolved := cfg
	resolved.keep_seconds = ws_room_pick(resolved.keep_seconds, opts.keep_seconds, WS_ROOM_DEFAULT_KEEP_SECONDS)
	resolved.max_rooms = ws_room_pick(resolved.max_rooms, opts.max_rooms, WS_ROOM_DEFAULT_MAX_ROOMS)
	resolved.max_history_bytes = ws_room_pick(resolved.max_history_bytes, opts.max_history_bytes, WS_ROOM_HISTORY_TOTAL_MAX_BYTES)
	rr.cfg = resolved
	handlers := Ws_Handlers(S){
		open = proc(ws: ^Ws(S)) {
			ws_room_handle_open(ws)
		},
		message = proc(ws: ^Ws(S), kind: Ws_Kind, data: []u8) {
			ws_room_handle_message(ws, kind, data)
		},
		close = proc(ws: ^Ws(S), code: u16, reason: string) {
			_ = code
			_ = reason
			ws_room_handle_close(ws)
		},
	}
	ws_register_room(a, pattern, handlers, opts, rr, mws, false)
}

@(private)
ws_room_pick :: proc(first, second, fallback: int) -> int {
	if first > 0 {
		return first
	}
	if second > 0 {
		return second
	}
	return fallback
}

// ws_room_count returns the number of members of topic on all loops of the app and its mounts.
// The first argument may be the app, a connection of a handler, or the context of an HTTP handler.
ws_room_count :: proc(from: $P, topic: string) -> int {
	state := ws_state(from)
	if state == nil {
		return 0
	}
	total := ws_room_members(state, topic)
	for other in state.all {
		if other != state {
			total += ws_room_members(other, topic)
		}
	}
	return total
}

// ws_publish_json marshals value with njson and publishes it to topic on all loops, joining the room history when topic is a room; a loop with a full queue refuses and its members miss it, counted only by ws_publish_refusals.
// The first argument may be the app, a connection of a handler, or the context of an HTTP handler.
ws_publish_json :: proc(from: $P, topic: string, value: $T) -> bool {
	state := ws_state(from)
	if state == nil {
		return false
	}
	data, err := njson.marshal(value, njson.MARSHAL_DEFAULT, state.allocator)
	if err != .None {
		return false
	}
	defer delete(data, state.allocator)
	room := ws_room_acquire_tree(state, topic)
	if room == nil {
		return ws_publish_raw(state, topic, .Text, data, nil)
	}
	// Encode and compress before the room lock; not client text, so validate the JSON output.
	pub := ws_pub_prepare_raw(state, topic, .Text, data, true, nil, room)
	ok := false
	sync.mutex_lock(&room.mutex)
	room.seq += 1
	seq := room.seq
	ws_room_history_add_locked(room, string(data), seq)
	if pub != nil {
		pub.seq = seq
		accepted, refused := ws_pub_dispatch(state, pub)
		ok = accepted && !refused
	}
	sync.mutex_unlock(&room.mutex)
	if pub != nil {
		ws_pub_release(rawptr(pub))
	}
	ws_room_release_holder(room)
	return ok
}

// ws_room_members returns the member count of topic in one app state.
@(private)
ws_room_members :: proc(state: ^Ws_App, topic: string) -> int {
	if state == nil {
		return 0
	}
	sync.mutex_lock(&state.rooms_mu)
	room := state.rooms[topic]
	count := 0
	if room != nil {
		sync.mutex_lock(&room.mutex)
		count = room.members
		sync.mutex_unlock(&room.mutex)
	}
	sync.mutex_unlock(&state.rooms_mu)
	return count
}

@(private)
ws_room_try_acquire :: proc(state: ^Ws_App, topic: string) -> ^Ws_Room_Info {
	if state == nil {
		return nil
	}
	sync.mutex_lock(&state.rooms_mu)
	room := state.rooms[topic]
	if room != nil {
		room.holders += 1
	}
	sync.mutex_unlock(&state.rooms_mu)
	return room
}

// ws_room_acquire_tree finds a room of topic in state or a mounted app state and pins it.
@(private)
ws_room_acquire_tree :: proc(state: ^Ws_App, topic: string) -> ^Ws_Room_Info {
	if state == nil {
		return nil
	}
	if room := ws_room_try_acquire(state, topic); room != nil {
		return room
	}
	if state.all == nil {
		return nil
	}
	for other in state.all {
		if other == nil || other == state {
			continue
		}
		if room := ws_room_try_acquire(other, topic); room != nil {
			return room
		}
	}
	return nil
}

@(private)
ws_room_release_holder :: proc(room: ^Ws_Room_Info) {
	if room == nil || room.state == nil {
		return
	}
	sync.mutex_lock(&room.state.rooms_mu)
	if room.holders > 0 {
		room.holders -= 1
	}
	sync.mutex_unlock(&room.state.rooms_mu)
}

// ws_room_get_or_create returns the room of topic with one holder reference, making it when new.
// A new room always opens, even when the shared history budget is full; it then keeps no history
// until budget frees, while its messages are delivered normally. When max_rooms is reached, empty
// rooms are freed at once, scanning at most once a second; only then is a new room refused.
@(private)
ws_room_get_or_create :: proc(state: ^Ws_App, topic: string, cfg: Ws_Room($S)) -> (room: ^Ws_Room_Info, status: Ws_Room_Get) {
	if state == nil || len(topic) == 0 {
		return nil, .Out_Of_Memory
	}
	max_rooms := cfg.max_rooms if cfg.max_rooms > 0 else WS_ROOM_DEFAULT_MAX_ROOMS
	history_cap := cfg.max_history_bytes if cfg.max_history_bytes > 0 else WS_ROOM_HISTORY_TOTAL_MAX_BYTES
	keep := cfg.keep_seconds if cfg.keep_seconds > 0 else WS_ROOM_DEFAULT_KEEP_SECONDS
	sync.mutex_lock(&state.rooms_mu)
	evicted := false
	for {
		if existing := state.rooms[topic]; existing != nil {
			existing.holders += 1
			sync.mutex_lock(&existing.mutex)
			if cfg.history > existing.history_max {
				existing.history_max = cfg.history
			}
			if keep > existing.keep_seconds {
				existing.keep_seconds = keep
			}
			if history_cap > existing.max_history_bytes {
				existing.max_history_bytes = history_cap
			}
			sync.mutex_unlock(&existing.mutex)
			sync.mutex_unlock(&state.rooms_mu)
			return existing, .Ok
		}
		if max_rooms <= 0 || len(state.rooms) < max_rooms {
			break
		}
		if evicted || (state.room_evict_valid &&
			time.tick_since(state.room_evict_scan) < WS_ROOM_EVICT_SCAN_MIN_INTERVAL) {
			sync.mutex_unlock(&state.rooms_mu)
			return nil, .Full
		}
		evicted = true
		ws_rooms_evict_empty(state, time.tick_now())
	}
	topic_copy, cerr := strings.clone(topic, state.allocator)
	if cerr != nil {
		sync.mutex_unlock(&state.rooms_mu)
		return nil, .Out_Of_Memory
	}
	created, rerr := new(Ws_Room_Info, state.allocator)
	if rerr != nil || created == nil {
		delete(topic_copy, state.allocator)
		sync.mutex_unlock(&state.rooms_mu)
		return nil, .Out_Of_Memory
	}
	created^ = Ws_Room_Info{
		state             = state,
		topic             = topic_copy,
		allocator         = state.allocator,
		entries           = make([dynamic]Ws_Room_Entry, 0, 0, state.allocator),
		history_max       = max(cfg.history, 0),
		keep_seconds      = keep,
		max_history_bytes = history_cap,
		empty_since       = time.tick_now(),
		empty_valid       = true,
		holders           = 1,
	}
	state.rooms[topic_copy] = created
	sync.mutex_unlock(&state.rooms_mu)
	return created, .Ok
}

@(private)
ws_route_waiting_limit :: proc(route: ^Ws_Route($S)) -> int {
	if route == nil || route.max_waiting == 0 {
		return 64 * 1024
	}
	return route.max_waiting
}

// ws_room_handle_open joins the connection to its room, replays history and counts the member.
@(private)
ws_room_handle_open :: proc(ws: ^Ws($S)) {
	if ws == nil || ws._route == nil || ws._loop == nil {
		return
	}
	route := (^Ws_Route(S))(ws._route)
	if route == nil || route.room == nil {
		return
	}
	cfg := route.room.cfg
	topic := ws.path
	if cfg.topic != nil {
		topic = cfg.topic(ws)
	}
	if ws._closed {
		return
	}
	if len(topic) == 0 {
		topic = ws.path
	}
	if cfg.join != nil && !cfg.join(ws) {
		ws_close(ws, 1008, "join refused")
		return
	}
	if ws._closed {
		return
	}
	state := route.app_ws
	if state == nil {
		state = ws._loop.app
	}
	room, gstatus := ws_room_get_or_create(state, topic, cfg)
	if room == nil {
		if gstatus == .Full {
			ws_close(ws, 1013, "room limit")
		} else {
			ws_close(ws, 1011, "room unavailable")
		}
		return
	}
	member, err := new(Ws_Room_Member, ws._loop.allocator)
	if err != nil || member == nil {
		ws_room_release_holder(room)
		ws_close(ws, 1011, "out of memory")
		return
	}
	member.room = room
	sync.mutex_lock(&room.mutex)
	limit := ws_route_waiting_limit(route)
	if limit >= 0 && ws_room_history_wire_bytes_locked(room) > limit {
		sync.mutex_unlock(&room.mutex)
		ws_room_release_holder(room)
		free(member, ws._loop.allocator)
		ws_close(ws, 1013, "history too large")
		return
	}
	for entry in room.entries {
		res := ws_send(ws, entry.text)
		if res != .Sent {
			sync.mutex_unlock(&room.mutex)
			ws_room_release_holder(room)
			free(member, ws._loop.allocator)
			ws_close(ws, 1013, "history unavailable")
			return
		}
	}
	member.joined_seq = room.seq
	ws._aux = rawptr(member)
	sync.atomic_store_explicit(&room.last_join_seq, room.seq, .Release)
	joined := ws_join(ws, room.topic)
	if joined {
		room.members += 1
		room.empty_valid = false
	} else {
		ws._aux = nil
	}
	sync.mutex_unlock(&room.mutex)
	if !joined {
		ws_room_release_holder(room)
		free(member, ws._loop.allocator)
		ws_close(ws, 1011, "subscribe failed")
		return
	}
	ws_room_release_holder(room)
}

// ws_room_handle_message transforms one text message and publishes it to the room. The frame is
// validated, encoded and compressed before the room lock; inside it only the number, the history
// entry and the queueing happen. When a loop's queue is full it refuses the publication: its
// members miss the message and only the ws_publish_refusals counter records the refusal.
@(private)
ws_room_handle_message :: proc(ws: ^Ws($S), kind: Ws_Kind, data: []u8) {
	if ws == nil || ws._route == nil || kind != .Text {
		return
	}
	member := cast(^Ws_Room_Member)ws._aux
	if member == nil {
		return
	}
	route := (^Ws_Route(S))(ws._route)
	if route == nil || route.room == nil {
		return
	}
	cfg := route.room.cfg
	text := string(data)
	out, send := text, true
	if cfg.message != nil {
		out, send = cfg.message(ws, text)
	}
	if !send {
		return
	}
	if ws._closed {
		return
	}
	room := member.room
	state := ws._loop.app
	if state == nil {
		state = route.app_ws
	}
	skip := rawptr(nil)
	if cfg.no_echo {
		skip = rawptr(ws._conn)
	}
	unchanged := cfg.message == nil
	if !unchanged && len(out) == len(data) {
		unchanged = raw_data(transmute([]u8)out) == raw_data(data)
	}
	pub := ws_pub_prepare_raw(state, room.topic, .Text, transmute([]u8)out, !unchanged, skip, room)
	sync.mutex_lock(&room.mutex)
	room.seq += 1
	seq := room.seq
	ws_room_history_add_locked(room, out, seq)
	if pub != nil {
		pub.seq = seq
		_, _ = ws_pub_dispatch(state, pub)
	}
	sync.mutex_unlock(&room.mutex)
	if pub != nil {
		ws_pub_release(rawptr(pub))
	}
}

// ws_room_handle_close leaves the room and frees its per-connection state.
@(private)
ws_room_handle_close :: proc(ws: ^Ws($S)) {
	if ws == nil {
		return
	}
	member := cast(^Ws_Room_Member)ws._aux
	if member == nil {
		return
	}
	ws._aux = nil
	room := member.room
	allocator := ws._loop.allocator
	if ws._route != nil {
		route := (^Ws_Route(S))(ws._route)
		if route != nil && route.room != nil && route.room.cfg.leave != nil {
			route.room.cfg.leave(ws)
		}
	}
	sync.mutex_lock(&room.mutex)
	if room.members > 0 {
		room.members -= 1
	}
	if room.members == 0 {
		room.empty_since = time.tick_now()
		room.empty_valid = true
	}
	sync.mutex_unlock(&room.mutex)
	free(member, allocator)
}
