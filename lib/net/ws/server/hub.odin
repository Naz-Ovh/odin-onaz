package ws_server

// Per-loop hub: owns the loop post hook (publication drain plus
// connection reaping) and the graveyard of cleaned connections.
// cleanup_conn cannot free a Conn immediately: a handler may
// terminate its own connection, and the caller (feed loop, flush)
// still inspects the Conn after the handler returns. Cleaned
// connections are therefore reaped by the post hook at the end of
// the iteration that closed them. One Server per Loop.
//
// The hub lives in loop.user_data (tagged with a magic word so a
// user-supplied user_data is never mistaken for one). Installing
// the hub takes over post and user_data, chaining the previous
// values; destroy_hub restores them.

import "base:runtime"
import loop "onaz:net/loop"

HUB_MAGIC :: u32(0x5753_4855) // "WSHU"

// Loop_Hub is the per-loop bookkeeping record [low level]. Users
// normally never touch it: server_init and connect create it.
Loop_Hub :: struct {
	magic:     u32,
	allocator: runtime.Allocator,
	loop_ptr:  ^loop.Loop,
	prev_post: loop.Hook,
	prev_user: rawptr,
	server:    ^Server,
	// graveyard has len == capacity; graveyard_len entries are live.
	graveyard: []^Conn,
	graveyard_len: int,
	buffers:   Loop_Buffers,
}

// find_hub returns the hub installed on l, or nil. It reads the
// magic word of whatever user_data points at; any live user_data
// struct is safe to read, and only a hub carries the magic.
find_hub :: proc(l: ^loop.Loop) -> ^Loop_Hub {
	if l == nil || l.user_data == nil {
		return nil
	}
	hub := cast(^Loop_Hub)l.user_data
	if hub.magic != HUB_MAGIC {
		return nil
	}
	return hub
}

// ensure_hub returns the hub for l, creating and installing it
// when this is the first ws_server user on the loop.
ensure_hub :: proc(l: ^loop.Loop, allocator := context.allocator) -> (^Loop_Hub, Error) {
	if l == nil {
		return nil, .Invalid
	}
	if existing := find_hub(l); existing != nil {
		return existing, .None
	}
	hub, aerr := new(Loop_Hub, allocator)
	if aerr != nil || hub == nil {
		return nil, .Out_Of_Memory
	}
	hub^ = Loop_Hub{
		magic = HUB_MAGIC,
		allocator = allocator,
		loop_ptr = l,
		prev_post = l.post,
		prev_user = l.user_data,
	}
	l.post = hub_post
	l.user_data = hub
	return hub, .None
}

hub_post :: proc(l: ^loop.Loop, data: rawptr) {
	hub := cast(^Loop_Hub)data
	if hub == nil || hub.magic != HUB_MAGIC {
		return
	}
	if hub.server != nil && !hub.server.destroyed {
		drain_pending(hub.server)
	}
	reap_graveyard(hub)
	if hub.prev_post != nil {
		hub.prev_post(l, hub.prev_user)
	}
}

reap_graveyard :: proc(hub: ^Loop_Hub) {
	for i in 0 ..< hub.graveyard_len {
		free_conn(hub.graveyard[i])
		hub.graveyard[i] = nil
	}
	hub.graveyard_len = 0
}

// defer_or_free either graveyards a cleaned Conn for the next post
// hook, or frees it now when its loop has no hub any more (the
// server was destroyed first; that caller must already be outside
// handler dispatch).
defer_or_free :: proc(c: ^Conn) {
	hub := find_hub(c.loop_ptr)
	if hub == nil {
		free_conn(c)
		return
	}
	grown, ok := vec_reserve(hub.graveyard, hub.graveyard_len, 64, hub.allocator)
	if !ok {
		free_conn(c)
		return
	}
	hub.graveyard = grown
	hub.graveyard[hub.graveyard_len] = c
	hub.graveyard_len += 1
}

// destroy_hub reaps the graveyard, restores the pre-hub post hook
// and user_data, and frees the hub.
destroy_hub :: proc(l: ^loop.Loop) {
	hub := find_hub(l)
	if hub == nil {
		return
	}
	reap_graveyard(hub)
	if l.post == hub_post {
		l.post = hub.prev_post
		l.user_data = hub.prev_user
	}
	a := hub.allocator
	delete(hub.graveyard, a)
	release_buffers(&hub.buffers, a)
	free(hub, a)
}