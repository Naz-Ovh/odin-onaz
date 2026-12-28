package ono

import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"
import ws_server "onaz:net/ws/server"

// WS_TOPIC_MAX_NAME_BYTES bounds one ruled topic name.
WS_TOPIC_MAX_NAME_BYTES :: 1024

// WS_TOPIC_MAX_PATTERN_BYTES bounds one registered topic pattern.
WS_TOPIC_MAX_PATTERN_BYTES :: 256

// WS_TOPIC_DEFAULT_HISTORY_BYTES is the history byte limit of one topic when the rule leaves it at zero.
WS_TOPIC_DEFAULT_HISTORY_BYTES :: 64 * 1024

// WS_TOPIC_DEFAULT_MAX_TOPICS is how many topics one pattern keeps alive when the rule leaves it at zero.
WS_TOPIC_DEFAULT_MAX_TOPICS :: 10_000

// WS_TOPIC_DEFAULT_KEEP_SECONDS is how long an empty topic stays when no shorter keep time applies.
WS_TOPIC_DEFAULT_KEEP_SECONDS :: 60

// WS_TOPIC_PENDING_MAX_KEYS bounds the keys one slow member keeps for the Newest rule.
WS_TOPIC_PENDING_MAX_KEYS :: 64

// WS_TOPIC_WAITING_DEFAULT_BYTES is the waiting limit of a ruled topic when the route is unlimited.
WS_TOPIC_WAITING_DEFAULT_BYTES :: 64 * 1024

// WS_TOPIC_SEQ_MAX is the largest sequence a ruled topic may give: 2^53-1, exact in JavaScript.
WS_TOPIC_SEQ_MAX :: u64(9007199254740991)

// WS_TOPIC_HISTORY_LIMIT caps the history count setting of one pattern.
@(private)
WS_TOPIC_HISTORY_LIMIT :: 1_000_000

// WS_TOPIC_HISTORY_BYTES_LIMIT caps the history byte setting of one pattern.
@(private)
WS_TOPIC_HISTORY_BYTES_LIMIT :: 256 * 1024 * 1024

// WS_TOPIC_COUNT_LIMIT caps the topic and member setting of one pattern.
@(private)
WS_TOPIC_COUNT_LIMIT :: 1_000_000

// WS_TOPIC_SLOW_POS_MASK holds the slow list place plus one in the low bits of slow_word; zero is not slow.
@(private)
WS_TOPIC_SLOW_POS_MASK :: u32(0x0fff_ffff)

// WS_TOPIC_MEMBER_DEAD marks a member unlinked from every list; set before its record is freed at the turn end.
@(private)
WS_TOPIC_MEMBER_DEAD :: u32(1 << 28)

// WS_TOPIC_MEMBER_CLOSE marks a member the Close rule will end at the next flush.
@(private)
WS_TOPIC_MEMBER_CLOSE :: u32(1 << 29)

// WS_TOPIC_MEMBER_LAST_SKIP caches the skip choice of the current publication token of a part.
@(private)
WS_TOPIC_MEMBER_LAST_SKIP :: u32(1 << 30)

// Ws_Topic_Slow tells what happens to a member of a ruled topic whose output waits.
// .Close ends it with 1013. .Drop sends one missed notice later. .Newest keeps the newest message of each key.
Ws_Topic_Slow :: enum u8 {
	Close,
	Drop,
	Newest,
}

// Ws_Topic_Rule is the rule of one topic pattern. Zero fields take the defaults in their trailing comments.
Ws_Topic_Rule :: struct {
	history:         int, // Messages kept per topic. 0 keeps none.
	recent:          int, // Newest kept messages a join without since (or after a reset) gets first. 0 = none.
	history_bytes:   int, // Bytes of kept messages per topic. 0 = 64 KiB.
	history_seconds: int, // Age limit of kept messages, in seconds. 0 is no limit.
	slow:            Ws_Topic_Slow, // .Close (0) by default.
	max_topics:      int, // Topics alive at once for this pattern. 0 = 10,000.
	max_members:     int, // Members of one topic. 0 is no limit.
	keep_seconds:    int, // Seconds an empty topic stays. 0 uses history_seconds, else 60.
	presence:        bool, // Turn on presence for the topic.
	presence_ms:     int, // Presence flush period, in milliseconds. 0 = 50.
	max_me_bytes:    int, // Largest encoded presence value, in bytes. 0 = 1024.
	presence_max:    int, // Most members a full list may name. 0 = 1000.
}

// Ws_Topic_Join_Result is the outcome of joining a topic, ruled or plain.
Ws_Topic_Join_Result :: enum u8 {
	Joined, // Joined; any replay went out in order.
	Joined_Gap, // Joined, but a reset goes out first.
	Full, // The topic or pattern is at its member or topic limit.
	Invalid, // Bad name, or a presence value over the limit.
	Closed, // The connection is closed.
	Unavailable, // Out of memory, or the engine refused the join.
}

// Ws_Topic_Publish_Result tells whether a publish used a topic rule, and how it ended.
Ws_Topic_Publish_Result :: enum u8 {
	Not_Ruled, // No pattern matches; the caller publishes plainly.
	Ruled_Ok, // The ruled publish was queued on every loop.
	Ruled_Failed, // A loop refused, or the message could not be made.
}

// Ws_Topic_Encode builds the wire payload of one ruled message for its sequence.
// Memory: the returned bytes belong to allocator; the caller frees them.
Ws_Topic_Encode :: proc(data: rawptr, seq: u64, allocator: mem.Allocator) -> ([]u8, bool)

// Ws_Topic_Pattern is one registered topic pattern with its resolved rule.
@(private)
Ws_Topic_Pattern :: struct {
	text:     string, // Owned clone; the pattern as registered.
	prefix:   string, // Exact name, or the part before the wildcard suffix. Slices into text.
	wildcard: bool,
	rule:     Ws_Topic_Rule,
	alive:    int, // Topics of this pattern in the tree map; guarded by the tree topics_mu.
}

// Ws_Topic_Entry is one kept message of a ruled topic.
@(private)
Ws_Topic_Entry :: struct {
	seq:   u64,
	frame: ^Ws_Frame_Data,
	key:   string, // Owned clone; empty for the whole topic.
	tick:  time.Tick,
	bytes: int,
}

// Ws_Topic_Pending is one message a slow Newest member keeps.
@(private)
Ws_Topic_Pending :: struct {
	key:   string, // Owned clone.
	frame: ^Ws_Frame_Data,
	seq:   u64,
}

// Ws_Topic_Pending_Box is the lazy slow state of one member, made only for a member that waits.
@(private)
Ws_Topic_Pending_Box :: struct {
	entries:     [dynamic]Ws_Topic_Pending,
	missed_last: u64,
	missed_count: u32,
}

// Ownership: a member record is owned by its connection list on its loop thread and is freed deferred at the turn end after unlinking.
// A part is owned by its topic and freed only when no holder, flight or member remains. A topic is freed only then, by the sweep or app destroy.
@(private)
Ws_Topic_Member :: struct {
	part:         ^Ws_Topic_Part, // Its topic part; the topic and loop are part.info and part.loop.
	presence_box: ^Ws_Presence_Box, // Its presence box on a presence topic, else nil.
	conn:         ^ws_server.Conn,
	pending:      ^Ws_Topic_Pending_Box,
	next:         ^Ws_Topic_Member, // Next membership of the same connection; reused as the dead list link after unlinking.
	joined_at:    u32, // Messages given before the join, plus one; zero when it joined before the first.
	token:        u32, // Last publication token of its part this member decided.
	counted_sub:  bool, // Counted in part.members_n; set only after the engine subscription succeeded.
	slow_word:    u32, // Low bits slow place plus one; high bits are the member flags above.
}

// Ws_Topic_Refused is one publication a loop queue refused, kept for its part until the loop applies it.
@(private)
Ws_Topic_Refused :: struct {
	seq:      u64, // First number of this entry; the only number of a Newest entry.
	last_seq: u64, // Last number of a merged Close or Drop range; equal to seq otherwise.
	key:      string, // Owned clone; only for the Newest rule.
	frame:    ^Ws_Frame_Data, // Held only for the Newest rule.
}

// Ws_Topic_Part is the part of one topic on one loop: members and tokens are touched only by that loop thread.
// The refused list is guarded by the topic mutex, because a publisher of any thread appends to it.
@(private)
Ws_Topic_Part :: struct {
	info:           ^Ws_Topic_Info,
	loop:           ^Ws_Loop,
	refused:        [dynamic]Ws_Topic_Refused,
	newest_join_at: u32, // Highest joined_at of the part; loop thread only after creation.
	token:          u32, // Publication counter of the part; loop thread only, zero is never given out.
	min_limit:      int, // Smallest waiting limit of its members; loop thread only after creation.
	members_n:      int, // Engine-subscribed ruled members of this part; loop thread only.
	slow_n:         int, // Members of this part in the loop slow list; loop thread only.
	refused_queued: bool, // In its loop refused-parts list; guarded by the loop mutex.
	slow_unmarked:  bool, // A slow mark failed to list; loop thread only, blocks the fast path for good.
	pres_head:      ^Ws_Presence_Box, // Presence boxes of this part; loop thread only.
	pres_walk:      ^Ws_Presence_Box, // Next box of a running presence delivery; loop thread only.
	pres_n:         int,             // Presence members of this part; guarded by the topic mutex.
}

// Ws_Topic_Info is one ruled topic: its history ring, sequence and member count, shared by every loop under its mutex.
@(private)
Ws_Topic_Info :: struct {
	mutex:       sync.Mutex,
	state:       ^Ws_App, // The tree root that owns the registry.
	pattern:     ^Ws_Topic_Pattern,
	name:        string, // Owned clone; registry key and wire name.
	allocator:   mem.Allocator,
	ring:        []Ws_Topic_Entry, // len == capacity; ring_head is the oldest entry, ring_len entries are live.
	ring_head:   int,
	ring_len:    int,
	bytes:       int,
	seq:         u64, // Newest number given; base_seq-1 before the first message.
	base_seq:    u64, // First number of this incarnation; reset jumps it forward.
	members:     int, // Members on all loops; guarded by mutex.
	presence:    ^Ws_Presence_Info, // Presence state of this topic; made at its first presence member.
	parts:       [dynamic]^Ws_Topic_Part,
	holders:     int, // Callers between the registry and this mutex; guarded by topics_mu.
	flights:     int, // Atomic in-flight deliveries; see Ws_Room_Info.flights.
	empty_since: time.Tick,
	empty_valid: bool,
}

// Ws_Topic_Pub is one ruled publication in flight. The frame and jobs live in _block with the key.
@(private)
Ws_Topic_Pub :: struct {
	refs:      int,
	allocator: mem.Allocator,
	frame:     ^Ws_Frame_Data,
	info:      ^Ws_Topic_Info,
	seq:       u64,
	key:       string, // Slice into _block.
	jobs:      []Ws_Job,
	_block:    []u8,
}

// Ws_Topic_Get is the outcome of looking a ruled topic up.
@(private)
Ws_Topic_Get :: enum u8 {
	Ok,
	Not_Found,
	No_Pattern,
	Full,
	Out_Of_Memory,
}

// Ws_Topic_Send_Result is the outcome of one ruled send attempt on a loop.
@(private)
Ws_Topic_Send_Result :: enum u8 {
	Sent,
	Full,
	Closed,
}

// ws_topic_now_us returns the wall clock in microseconds, capped below 2^53.
@(private)
ws_topic_now_us :: proc() -> u64 {
	ns := time.to_unix_nanoseconds(time.now())
	if ns <= 0 {
		return 1
	}
	v := u64(ns / 1000)
	if v > WS_TOPIC_SEQ_MAX {
		return WS_TOPIC_SEQ_MAX
	}
	if v == 0 {
		return 1
	}
	return v
}

// ws_topic_tree_of returns the tree root owning the topic registry of state.
@(private)
ws_topic_tree_of :: proc(state: ^Ws_App) -> ^Ws_App {
	if state == nil {
		return nil
	}
	if state.topic_tree != nil {
		return state.topic_tree
	}
	return state
}

// ws_topic_keep_seconds resolves how long an empty topic of pattern stays.
@(private)
ws_topic_keep_seconds :: #force_inline proc(pattern: ^Ws_Topic_Pattern) -> int {
	if pattern.rule.keep_seconds > 0 {
		return pattern.rule.keep_seconds
	}
	if pattern.rule.history_seconds > 0 {
		return pattern.rule.history_seconds
	}
	return WS_TOPIC_DEFAULT_KEEP_SECONDS
}

// ws_topic_pattern_problem validates one pattern text and rule, returning a plain problem or empty.
@(private)
ws_topic_pattern_problem :: proc(pattern: string, rule: Ws_Topic_Rule) -> string {
	if len(pattern) == 0 {
		return "a topic pattern is empty"
	}
	if len(pattern) > WS_TOPIC_MAX_PATTERN_BYTES {
		return "a topic pattern is too long"
	}
	stars := 0
	for i in 0 ..< len(pattern) {
		ch := pattern[i]
		if ch <= ' ' || ch == 0x7f || ch == '"' || ch == '\\' {
			return "a topic pattern has a forbidden character"
		}
		if ch == '*' {
			stars += 1
		}
	}
	if stars > 0 {
		if stars != 1 || !strings.has_suffix(pattern, "/*") {
			return "a wildcard topic pattern must end in /*"
		}
		if len(pattern) <= 2 {
			return "a wildcard topic pattern needs a prefix"
		}
	}
	if rule.history < 0 || rule.history > WS_TOPIC_HISTORY_LIMIT {
		return "history is out of range"
	}
	if rule.recent < 0 || rule.recent > rule.history {
		return "recent is out of range"
	}
	if rule.history_bytes < 0 || rule.history_bytes > WS_TOPIC_HISTORY_BYTES_LIMIT {
		return "history_bytes is out of range"
	}
	if rule.history_seconds < 0 || rule.history_seconds > 60 * 60 * 24 * 366 {
		return "history_seconds is out of range"
	}
	if rule.max_topics < 0 || rule.max_topics > WS_TOPIC_COUNT_LIMIT {
		return "max_topics is out of range"
	}
	if rule.max_members < 0 || rule.max_members > WS_TOPIC_COUNT_LIMIT {
		return "max_members is out of range"
	}
	if rule.keep_seconds < 0 || rule.keep_seconds > 60 * 60 * 24 * 366 {
		return "keep_seconds is out of range"
	}
	if rule.presence_ms < 0 || rule.presence_ms > 3_600_000 {
		return "presence_ms is out of range"
	}
	if rule.max_me_bytes < 0 || rule.max_me_bytes > 1_048_576 {
		return "max_me_bytes is out of range"
	}
	if rule.presence_max < 0 || rule.presence_max > 1_000_000 {
		return "presence_max is out of range"
	}
	if int(rule.slow) < int(Ws_Topic_Slow.Close) || int(rule.slow) > int(Ws_Topic_Slow.Newest) {
		return "slow is out of range"
	}
	return ""
}

// ws_topic_name_valid tells whether a ruled topic name fits the engine limits.
@(private)
ws_topic_name_valid :: #force_inline proc(topic: string) -> bool {
	if len(topic) == 0 || len(topic) > WS_TOPIC_MAX_NAME_BYTES {
		return false
	}
	for i in 0 ..< len(topic) {
		ch := topic[i]
		if ch == 0 || ch == '"' || ch == '\\' {
			return false
		}
	}
	return true
}

// ws_topic_key_valid tells whether a Newest key fits the engine limits.
@(private)
ws_topic_key_valid :: #force_inline proc(key: string) -> bool {
	if len(key) > WS_TOPIC_MAX_NAME_BYTES {
		return false
	}
	for i in 0 ..< len(key) {
		ch := key[i]
		if ch == 0 {
			return false
		}
	}
	return true
}

// ws_topic_get returns the topic of name in the tree registry, holding one registry reference when create allows it.
@(private)
ws_topic_get :: proc(tree: ^Ws_App, name: string, create: bool) -> (^Ws_Topic_Info, Ws_Topic_Get) {
	if tree == nil {
		return nil, .Out_Of_Memory
	}
	sync.mutex_lock(&tree.topics_mu)
	defer sync.mutex_unlock(&tree.topics_mu)
	if existing := tree.topics[name]; existing != nil {
		existing.holders += 1
		return existing, .Ok
	}
	pattern := ws_topic_pattern_find(tree, name)
	if pattern == nil {
		return nil, .No_Pattern
	}
	if !create {
		return nil, .Not_Found
	}
	if pattern.alive >= pattern.rule.max_topics {
		return nil, .Full
	}
	name_copy, cerr := strings.clone(name, tree.allocator)
	if cerr != nil {
		return nil, .Out_Of_Memory
	}
	info, ierr := new(Ws_Topic_Info, tree.allocator)
	if ierr != nil || info == nil {
		delete(name_copy, tree.allocator)
		return nil, .Out_Of_Memory
	}
	base := ws_topic_now_us()
	if base <= tree.topic_seq_floor {
		base = tree.topic_seq_floor + 1
	}
	if base > WS_TOPIC_SEQ_MAX {
		base = WS_TOPIC_SEQ_MAX
	}
	info^ = Ws_Topic_Info{
		state       = tree,
		pattern     = pattern,
		name        = name_copy,
		allocator   = tree.allocator,
		parts       = make([dynamic]^Ws_Topic_Part, 0, 0, tree.allocator),
		seq         = base - 1,
		base_seq    = base,
		holders     = 1,
		empty_since = time.tick_now(),
		empty_valid = true,
	}
	tree.topics[name_copy] = info
	if tree.topics[name_copy] != info {
		delete(info.parts)
		delete(name_copy, tree.allocator)
		free(info, tree.allocator)
		return nil, .Out_Of_Memory
	}
	pattern.alive += 1
	return info, .Ok
}

// ws_topic_holder_done drops one registry reference of a topic.
@(private)
ws_topic_holder_done :: proc(info: ^Ws_Topic_Info) {
	if info == nil || info.state == nil {
		return
	}
	sync.mutex_lock(&info.state.topics_mu)
	if info.holders > 0 {
		info.holders -= 1
	}
	sync.mutex_unlock(&info.state.topics_mu)
}

// ws_topic_publish publishes one ruled message to topic on all loops. The first argument may be
// the app, a connection of a handler, or the context of an HTTP handler; all three name the same tree.
// Fails: .Ruled_Failed when a loop refused or the message could not be made; .Not_Ruled when the topic is not ruled.
// Thread: any thread. The encoder runs under the topic lock, so sequence assignment, history and
// the queueing of the per-loop jobs agree in sequence order.
// Use: ono.ws_topic_publish(&app, "prices/AAPL", "AAPL", encode, data) or ono.ws_topic_publish(ws, ...)
ws_topic_publish :: proc(from: $P, topic: string, key: string, encode: Ws_Topic_Encode, data: rawptr) -> Ws_Topic_Publish_Result {
	state := ws_state(from)
	if state == nil {
		return .Not_Ruled
	}
	tree := ws_topic_tree_of(state)
	if sync.atomic_load_explicit(&tree.topic_patterns_n, .Relaxed) == 0 {
		return .Not_Ruled
	}
	if !ws_topic_name_valid(topic) || !ws_topic_key_valid(key) || encode == nil {
		return .Not_Ruled
	}
	info, status := ws_topic_get(tree, topic, true)
	if info == nil {
		if status == .No_Pattern {
			return .Not_Ruled
		}
		return .Ruled_Failed
	}
	defer ws_topic_holder_done(info)
	stack_loops: [WS_PUB_LOOP_SNAPSHOT]^Ws_Loop
	loops, loops_owned := ws_pub_loop_snapshot(tree, stack_loops[:])
	defer if loops_owned {
		delete(loops, tree.allocator)
	}
	sync.mutex_lock(&info.mutex)
	ws_topic_maybe_reset_expired(info)
	if info.seq >= WS_TOPIC_SEQ_MAX {
		sync.mutex_unlock(&info.mutex)
		return .Ruled_Failed
	}
	info.seq += 1
	seq := info.seq
	payload, encoded := encode(data, seq, tree.allocator)
	if !encoded {
		info.seq -= 1
		sync.mutex_unlock(&info.mutex)
		return .Ruled_Failed
	}
	frame, fok := ws_topic_frame_new(tree, payload)
	payload_len := len(payload)
	if payload_len > 0 {
		delete(payload, tree.allocator)
	}
	if !fok {
		info.seq -= 1
		sync.mutex_unlock(&info.mutex)
		return .Ruled_Failed
	}
	ws_topic_history_add_locked(info, seq, frame, key, payload_len)
	pub := ws_topic_pub_alloc(tree, info, seq, key, frame, loops)
	refused_loops: [dynamic]^Ws_Loop
	refused_loops.allocator = tree.allocator
	accepted, refused := ws_topic_pub_dispatch(tree, pub, &refused_loops)
	if refused && len(refused_loops) > 0 {
		for loop_ptr in refused_loops {
			ws_topic_record_refused_locked(info, loop_ptr, seq, key, frame)
		}
	}
	delete(refused_loops)
	ws_frame_release(frame)
	sync.mutex_unlock(&info.mutex)
	if pub != nil {
		ws_topic_pub_release(rawptr(pub))
	}
	if pub == nil || !accepted || refused {
		return .Ruled_Failed
	}
	return .Ruled_Ok
}
