package ono

import "core:mem"
import "core:time"

// WS_SPACE_SHARD_COUNT is the number of locked shards of the app space registry.
@(private)
WS_SPACE_SHARD_COUNT :: 64

// WS_SPACE_SHARD_MASK selects the shard of one space key.
@(private)
WS_SPACE_SHARD_MASK :: WS_SPACE_SHARD_COUNT - 1

// WS_SPACE_DEFAULT_TICK_MS is the tick rate when a space route leaves it at zero.
WS_SPACE_DEFAULT_TICK_MS :: 50

// WS_SPACE_DEFAULT_IDLE_SECONDS is how long an empty space waits when the setting leaves it at zero.
WS_SPACE_DEFAULT_IDLE_SECONDS :: 30

// WS_SPACE_DEFAULT_MAX_SPACES is how many spaces one pattern keeps when the setting leaves it at zero.
WS_SPACE_DEFAULT_MAX_SPACES :: 10_000

// WS_SPACE_DEFAULT_MAX_MEMBERS is how many members one space keeps when the setting leaves it at zero.
WS_SPACE_DEFAULT_MAX_MEMBERS :: 1000

// WS_SPACE_WAITING_DEFAULT_BYTES is the waiting limit of a space member when the route is unlimited by default.
WS_SPACE_WAITING_DEFAULT_BYTES :: 64 * 1024

// Internal: the counted bytes one loop batches for one target loop in one turn.
WS_SPACE_OUTBOX_MAX_BYTES :: WS_QUEUE_MAX_BYTES

// Internal: hands a batch buffer over early once it holds this many counted bytes.
WS_SPACE_OUTBOX_FLUSH_BYTES :: 1024 * 1024

// Internal: the largest batch buffer a loop keeps for reuse.
WS_SPACE_SPARE_MAX_BYTES :: 64 * 1024

// Ws_Space_Slow tells what happens to a member whose output waits.
// .Close ends it with 1013. .Drop skips the message. .Newest is not supported for spaces.
Ws_Space_Slow :: enum u8 {
	Close,
	Drop,
	Newest,
}

// Internal: the outcome of the incoming check of one space message.
Ws_Space_Admit :: enum u8 {
	Ok,
	Drop,
	Close,
}

// Internal: runs on the member loop before the join, with the Ws view as rawptr.
Ws_Space_Enter :: proc(ws: rawptr, data: rawptr) -> bool

// Internal: makes the typed live value of a new space.
Ws_Space_Make_Live :: proc(data: rawptr, alloc: mem.Allocator) -> rawptr

// Internal: frees the typed live value of a dead space.
Ws_Space_Free_Live :: proc(live: rawptr, alloc: mem.Allocator)

// Internal: runs for the first member; false refuses the space with 1013.
Ws_Space_Start :: proc(live: rawptr) -> bool

// Internal: runs for one joining member; false refuses it with 1008.
Ws_Space_Open :: proc(live: rawptr, member: rawptr) -> bool

// Internal: runs once for a member that joined and leaves.
Ws_Space_Close :: proc(live: rawptr, member: rawptr)

// Internal: runs at the route rate with the time since the last tick.
Ws_Space_Tick :: proc(live: rawptr, dt: time.Duration)

// Internal: runs once at the end of a started space.
Ws_Space_Stop :: proc(live: rawptr)

// Internal: makes the one-block typed member view and returns it.
Ws_Space_Make_Member :: proc(data: rawptr, alloc: mem.Allocator) -> rawptr

// Internal: frees the typed extras of a member at its last reference.
Ws_Space_Destroy_Member :: proc(data: rawptr, member: rawptr, alloc: mem.Allocator)

// Internal: checks one incoming message before it is queued or handled.
Ws_Space_Admit_Fn :: proc(data: rawptr, member_view: rawptr, nbytes: int) -> Ws_Space_Admit

// Internal: handles one text or binary message on the owner loop.
Ws_Space_Message :: proc(live: rawptr, member_view: rawptr, kind: Ws_Kind, data: []u8, alloc: mem.Allocator)

// Internal: runs one space_call job on the owner loop.
Ws_Space_Call_Run :: proc(live: rawptr, run: rawptr, data: rawptr)

// Internal: the untyped configuration of one space route, filled by realtime.space.
Ws_Space_Rule :: struct {
	data:           rawptr,
	enter:          Ws_Space_Enter,
	make_live:      Ws_Space_Make_Live,
	free_live:      Ws_Space_Free_Live,
	start:          Ws_Space_Start,
	open:           Ws_Space_Open,
	close:          Ws_Space_Close,
	tick:           Ws_Space_Tick,
	stop:           Ws_Space_Stop,
	make_member:    Ws_Space_Make_Member,
	destroy_member: Ws_Space_Destroy_Member,
	admit:          Ws_Space_Admit_Fn,
	message:        Ws_Space_Message,
	call_run:       Ws_Space_Call_Run,
	tick_ms:        int,
	idle_seconds:   int,
	max_spaces:     int,
	max_members:    int,
	slow:           Ws_Space_Slow,
	max_user_conns: int,
}

// WS_SPACE_MEMBER_JOIN_QUEUED marks a member whose join record waits on the owner loop.
@(private)
WS_SPACE_MEMBER_JOIN_QUEUED :: u32(1 << 0)

// WS_SPACE_MEMBER_CONN_CLOSED marks a connection that closed on its loop.
@(private)
WS_SPACE_MEMBER_CONN_CLOSED :: u32(1 << 1)

// WS_SPACE_MEMBER_KICK marks a member the owner kicked; its later messages are dropped.
@(private)
WS_SPACE_MEMBER_KICK :: u32(1 << 2)

// Internal: the prepared data of one space route, in the prepare arena of its app.
Ws_Space_Route :: struct {
	using rule: Ws_Space_Rule,
	state:       ^Ws_App,
	max_waiting: int,
	alive:       u32, // Atomic count of the spaces of this route.
}

// Internal: one running space. Only the owner loop thread touches it.
// Memory: refs, ended and the registry are read by other threads with Acquire and written with Release, as noted on the fields.
Ws_Space :: struct {
	refs:         int, // Atomic.
	route:        ^Ws_Space_Route,
	live:         rawptr,
	key:          string, // Owned clone; the registry key.
	params:       []Param, // Owned clones; after the first member.
	owner:        ^Ws_Loop,
	owner_route:  ^Ws_Space_Owner_Route,
	allocator:    mem.Allocator,
	shard:        int,
	ended:        u32, // Atomic: 0 live, 1 ending or ended. Release store, Acquire load.
	members:      [dynamic]^Ws_Space_Member, // Owner loop only; never changes during a callback.
	parts:        [dynamic]^Ws_Space_Part, // Owner loop only; one per loop with joined members.
	next_id:      u64, // Owner loop only; never 0.
	leave_head:   ^Ws_Space_Member, // Owner loop only; deferred leaves through leave_next.
	leave_tail:   ^Ws_Space_Member, // Owner loop only.
	end_pending:  bool, // Owner loop only.
	busy:         int, // Owner loop only; callbacks of this space running now.
	started:      bool, // Owner loop only.
	stop_done:    bool, // Owner loop only.
	tick_next:    ^Ws_Space, // Owner route tick list.
	tick_prev:    ^Ws_Space,
	idle_next:    ^Ws_Space, // Owner route idle queue.
	idle_prev:    ^Ws_Space,
	in_tick:      bool,
	in_idle:      bool,
	owner_next:   ^Ws_Space, // Owner route list of all owned spaces.
	owner_prev:   ^Ws_Space,
	last_tick:    time.Tick,
	idle_at:      time.Tick,
}

// Internal: one membership; the typed view is this struct with its extras in one block.
// Memory: the record stays alive by refs until every loop, batch and job that held it lets go.
Ws_Space_Member :: struct {
	refs:        int, // Atomic.
	space:       ^Ws_Space,
	route:       ^Ws_Space_Route,
	loop:        ^Ws_Loop, // The loop of its connection.
	part:        ^Ws_Space_Part,
	ws:          rawptr, // The Ws view of its connection; loop thread of its loop only.
	handle_slot: i32,
	handle_gen:  u32,
	mid:         u64, // Set by the owner at the join; 0 before. Atomic, see the store helpers.
	user:        string, // Owned clone, snapshotted after enter on its loop.
	allocator:   mem.Allocator,
	part_next:   ^Ws_Space_Member, // Part list of its loop; that loop only.
	part_prev:   ^Ws_Space_Member, // Part list of its loop; that loop only.
	leave_next:  ^Ws_Space_Member, // Deferred leave queue; owner loop or fallback list of its loop.
	index:       u32, // Place in the members array of the space; owner loop only.
	state:       u32, // Atomic flags above.
	joined:      bool, // Owner loop only; the open callback accepted this member.
	in_part:     bool, // Its loop only; still linked in the part list.
	left_done:   bool, // Owner loop only; the leave already removed it from the array.
	close_done:  bool, // Owner loop only; the close callback already ran.
	leave_queued: bool, // Owner loop only; linked in the deferred leave queue.
	refused:     bool, // Its enter refused it; that loop only until the record dies.
}

// Internal: the part of one space on one loop.
// Thread: its member list is touched only on that loop; its joined count only by the owner loop.
Ws_Space_Part :: struct {
	refs:        int, // Atomic.
	space:       ^Ws_Space,
	loop:        ^Ws_Loop,
	head:        ^Ws_Space_Member,
	walk_next:   ^Ws_Space_Member, // Next of a running delivery on this loop.
	joined:      int, // Owner loop only; joined members in this part.
	close_before: u64, // Owner loop only; next_id at the last Close_Part told to this part.
	pend_head:   i32, // Its loop only: first Send_All record of a running batch, word offset + 1; 0 is none.
	pend_tail:   i32, // Its loop only: last record of that chain.
	pend_linked: bool, // Its loop only: in the list of waiting parts of a running batch.
	pend_link:   ^Ws_Space_Part, // Its loop only: next part of that list.
}

// ws_space_resolve picks value, or fallback when it is not set.
@(private)
ws_space_resolve :: #force_inline proc(value, fallback: int) -> int {
	return value if value > 0 else fallback
}

// Internal: prepares and registers one space route for realtime.space.
// Fails: returns a plain problem text, or empty on success. realtime.space notes the problem in ono.app_error.
// Thread: call before start, like every route registration.
ws_space_register :: proc(
	a: ^App($S),
	pattern: string,
	rule_in: Ws_Space_Rule,
	opts: Ws_Options,
	mws: []Middleware(S),
) -> string {
	root := app_root(a)
	if root == nil {
		return "no app"
	}
	if rule_in.slow == .Newest {
		return "slow Newest is not supported for spaces"
	}
	if int(rule_in.slow) < int(Ws_Space_Slow.Close) || int(rule_in.slow) > int(Ws_Space_Slow.Newest) {
		return "slow is out of range"
	}
	if rule_in.tick_ms < 0 || rule_in.idle_seconds < 0 || rule_in.max_spaces < 0 || rule_in.max_members < 0 || rule_in.max_user_conns < 0 {
		return "a space setting is negative"
	}
	if rule_in.make_live == nil || rule_in.make_member == nil || rule_in.message == nil {
		return "a space route misses a required callback"
	}
	state := ws_app_ensure(root)
	if state == nil {
		return "out of memory"
	}
	if ws_space_registry_ensure(state) == nil {
		return "out of memory"
	}
	alloc, ok := app_prep_allocator(a, "websocket space", pattern)
	if !ok {
		return "registration closed"
	}
	route, rerr := new(Ws_Space_Route, alloc)
	if rerr != nil || route == nil {
		return "out of memory"
	}
	rule := rule_in
	rule.tick_ms = ws_space_resolve(rule.tick_ms, WS_SPACE_DEFAULT_TICK_MS)
	rule.idle_seconds = ws_space_resolve(rule.idle_seconds, WS_SPACE_DEFAULT_IDLE_SECONDS)
	rule.max_spaces = ws_space_resolve(rule.max_spaces, WS_SPACE_DEFAULT_MAX_SPACES)
	rule.max_members = ws_space_resolve(rule.max_members, WS_SPACE_DEFAULT_MAX_MEMBERS)
	route^ = Ws_Space_Route{
		rule        = rule,
		state       = state,
		max_waiting = opts.max_waiting,
	}
	handlers := Ws_Handlers(S){
		open      = ws_space_open,
		message   = ws_space_message,
		close     = ws_space_close,
		user_data = rawptr(route),
	}
	ws_register_room(a, pattern, handlers, opts, nil, mws, true)
	return ""
}
