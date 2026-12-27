package ono

import "core:mem"
import "core:sync"
import "onaz:net/sse"

// DEFAULT_CHANNEL_MAX_BYTES limits the history when Channel_Options leaves it 0.
DEFAULT_CHANNEL_MAX_BYTES :: 256 * 1024

// Channel_Options configures a channel. history 0 keeps no past events.
Channel_Options :: struct {
	history:   int, // The number of past events that a late client can get.
	max_bytes: int, // The most bytes of the history; 0 means 256 KB.
}

// Channel sends one event to many streams. channel_destroy frees what it holds; the small record
// stays, so that a late call does nothing (see LIVE_DESTROYED_KEEP).
Channel :: struct {
	mu:        sync.Mutex,
	data:      ^Channel_Data, // Nil once destroyed.
	registry:  ^Channel_Registry,
	allocator: mem.Allocator,
}

// Channel_Data is what a live channel holds. Guarded by the mutex of its channel.
@(private)
Channel_Data :: struct {
	options: Channel_Options,
	parts:   [dynamic]^Channel_Part, // One for each loop with members.
	history: [dynamic]^Live_Msg, // The oldest is at head.
	head:    int,
	bytes:   int,
}

// Channel_Part is the members of one channel on one loop. The member list belongs to the loop thread.
@(private)
Channel_Part :: struct {
	ch:         ^Channel,
	ll:         ^Live_Loop,
	count:      int, // Members and joins on their way. Guarded by ch.mu.
	members:    [dynamic]^Live_Slot,
	delivering: bool, // Members that leave now only empty their place.
	gaps:       int,
}

// channel_make creates a channel of the app. History and events use the allocator of the app,
// which must be safe to use from several threads. It fails at LIVE_MAX_CHANNELS.
@(require_results)
channel_make :: proc(app: ^App($S), opts := Channel_Options{}) -> (^Channel, bool) {
	root := app_root(app) if app != nil else nil
	if root == nil || root._channels == nil {
		return nil, false
	}
	return channel_open(root._channels, opts)
}

// channel_open gives a record of the registry an empty channel.
@(private, require_results)
channel_open :: proc(registry: ^Channel_Registry, opts: Channel_Options) -> (^Channel, bool) {
	allocator := registry.allocator
	data, err := new(Channel_Data, allocator)
	if err != nil {
		return nil, false
	}
	data.options = opts
	if data.options.max_bytes <= 0 {
		data.options.max_bytes = DEFAULT_CHANNEL_MAX_BYTES
	}
	data.parts = make([dynamic]^Channel_Part, 0, 0, allocator)
	data.history = make([dynamic]^Live_Msg, 0, 0, allocator)
	ch := channel_record(registry)
	if ch == nil {
		free(data, allocator)
		return nil, false
	}
	sync.mutex_lock(&ch.mu)
	ch.data = data
	sync.mutex_unlock(&ch.mu)
	return ch, true
}

// channel_join makes the stream a member, from any thread; it stays one until it ends. With
// last_event_id, the events of the history after that id come first; an id that the history no
// longer has gives all of it. Joining twice does nothing.
channel_join :: proc(ch: ^Channel, live: Live($S), last_event_id := "") -> bool {
	ll := live.loop
	if ch == nil || ll == nil {
		return false
	}
	sync.mutex_lock(&ch.mu)
	data := ch.data
	ok := data != nil
	if ok {
		sync.mutex_lock(&ll.mu)
		ok = live_find_open_locked(ll, live.id) != nil
		if ok {
			ok = channel_join_locked(ch, data, ll, live.id, last_event_id)
		}
		sync.mutex_unlock(&ll.mu)
	}
	sync.mutex_unlock(&ch.mu)
	live_run_own(ll)
	return ok
}

// channel_join_locked queues the join and the missed events, with both mutexes held, so that no
// send comes between them.
@(private, require_results)
channel_join_locked :: proc(ch: ^Channel, data: ^Channel_Data, ll: ^Live_Loop, id: Live_Id, last_event_id: string) -> bool {
	part := channel_part(ch, data, ll)
	if part == nil || len(ll.inbox) >= LIVE_LOOP_QUEUE_ITEMS || !live_append_locked(ll, Live_Item{kind = .Join, slot = id.slot, generation = id.generation, part = part}) {
		return false
	}
	part.count += 1
	if last_event_id == "" {
		return true
	}
	start := data.head
	for i := len(data.history) - 1; i >= data.head; i -= 1 {
		if data.history[i].id == last_event_id {
			start = i + 1
			break
		}
	}
	for msg in data.history[start:] {
		if !live_append_locked(ll, Live_Item{kind = .Replay, slot = id.slot, generation = id.generation, msg = msg}) {
			// A gap is worse than a new start: the client connects again with the same id.
			return !live_append_locked(ll, Live_Item{kind = .Drop, slot = id.slot, generation = id.generation})
		}
		live_msg_retain(msg)
	}
	return true
}

// channel_part finds or makes the part of one loop. ch.mu is held.
@(private, require_results)
channel_part :: proc(ch: ^Channel, data: ^Channel_Data, ll: ^Live_Loop) -> ^Channel_Part {
	for part in data.parts {
		if part.ll == ll {
			return part
		}
	}
	part, err := new(Channel_Part, ch.allocator)
	if err != nil {
		return nil
	}
	part.ch, part.ll = ch, ll
	part.members = make([dynamic]^Live_Slot, 0, 0, ch.allocator)
	if _, aerr := append(&data.parts, part); aerr != nil {
		channel_part_free(part)
		return nil
	}
	return part
}

// channel_send encodes ev once and hands it to every member, from any thread, without waiting.
// It returns the number of streams it was handed to (a join on its way counts): 0 for a destroyed
// channel and for an event the encoder refuses. A loop whose queue is full gets nothing.
channel_send :: proc(ch: ^Channel, ev: sse.Event) -> int {
	if ch == nil {
		return 0
	}
	msg := live_msg_event(ev, ch.allocator)
	if msg == nil {
		return 0
	}
	defer live_msg_release(msg)
	count := 0
	own := false
	sync.mutex_lock(&ch.mu)
	if data := ch.data; data != nil {
		channel_remember(data, msg)
		for part in data.parts {
			if part.count == 0 {
				continue
			}
			ll := part.ll
			sync.mutex_lock(&ll.mu)
			n := len(msg.framed)
			if ll.active && ll.inbox_bytes <= LIVE_LOOP_QUEUE_BYTES - n &&
			   live_append_locked(ll, Live_Item{kind = .Send, part = part, msg = msg}) {
				live_msg_retain(msg)
				ll.inbox_bytes += n
				count += part.count
				own = own || ll == live_current
			}
			sync.mutex_unlock(&ll.mu)
		}
	}
	sync.mutex_unlock(&ch.mu)
	if own {
		live_run_own(live_current)
	}
	return count
}

// channel_remember adds msg to the history and drops the oldest events over the limits.
@(private)
channel_remember :: proc(data: ^Channel_Data, msg: ^Live_Msg) {
	if data.options.history <= 0 {
		return
	}
	// Without memory the event is only missing from the history.
	if _, err := append(&data.history, msg); err != nil {
		return
	}
	live_msg_retain(msg)
	data.bytes += len(msg.framed)
	for data.head < len(data.history) &&
	    (len(data.history) - data.head > data.options.history || data.bytes > data.options.max_bytes) {
		old := data.history[data.head]
		data.bytes -= len(old.framed)
		live_msg_release(old)
		data.head += 1
	}
	if data.head > 0 && data.head >= len(data.history) / 2 {
		remove_range(&data.history, 0, data.head)
		data.head = 0
	}
}

// channel_destroy drops the members and the history, from any thread. The streams stay open.
// Later calls on the channel do nothing.
channel_destroy :: proc(ch: ^Channel) {
	if ch == nil {
		return
	}
	own: ^Live_Loop
	sync.mutex_lock(&ch.mu)
	data := ch.data
	ch.data = nil
	if data != nil {
		for part in data.parts {
			ll := part.ll
			sync.mutex_lock(&ll.mu)
			if ll.active {
				// Without memory the part stays with its members and gets no more events.
				if live_append_locked(ll, Live_Item{kind = .Drop_Part, part = part}) && ll == live_current {
					own = ll
				}
			} else {
				// The loop has ended; it may still finish its queue, so the part waits for app_destroy.
				_, _ = append(&ll.orphans, part) // Without memory the part is not freed.
			}
			sync.mutex_unlock(&ll.mu)
		}
	}
	sync.mutex_unlock(&ch.mu)
	if data != nil {
		for msg in data.history[data.head:] {
			live_msg_release(msg)
		}
		delete(data.history)
		delete(data.parts)
		free(data, ch.allocator)
		channel_retire(ch) // Last: the record may be used again after this.
	}
	if own != nil {
		live_run_own(own)
	}
}
