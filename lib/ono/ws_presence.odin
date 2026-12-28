package ono

import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"
import "onaz:net/loop"

// WS_TOPIC_DEFAULT_PRESENCE_MS is the flush period of presence when the rule leaves it at zero.
WS_TOPIC_DEFAULT_PRESENCE_MS :: 50

// WS_TOPIC_DEFAULT_MAX_ME_BYTES is the me size limit of presence when the rule leaves it at zero.
WS_TOPIC_DEFAULT_MAX_ME_BYTES :: 1024

// WS_TOPIC_DEFAULT_PRESENCE_MAX is the member limit of a full list when the rule leaves it at zero.
WS_TOPIC_DEFAULT_PRESENCE_MAX :: 1000

// Ws_Presence_Member is one member of a presence topic as ws_presence_members returns it.
Ws_Presence_Member :: struct {
	id:   u64, // Topic id of the member, from 1 up.
	user: string, // Identified id of the connection, or "".
	me:   string, // JSON text of the last value, or "null".
}

// Ws_Presence_Record is one immutable version of a presence member: identity, user and me JSON.
@(private)
Ws_Presence_Record :: struct {
	refs:      int, // Atomic.
	allocator: mem.Allocator,
	id:        u64,
	user:      string, // Owned clone.
	me:        string, // Owned clone of the JSON text.
}

// Ws_Presence_State is the delivery state of one membership, owned by its loop thread.
@(private)
Ws_Presence_State :: enum u8 {
	New, // Joined, has not received a list yet; counted in need_list.
	Fresh, // Needs a list again; counted in need_list.
	Current, // Fully told; only changes arrive.
	Waiting, // A send was refused as slow; the drain makes it Fresh again.
}

// Ws_Presence_Entry is the shared state of one presence membership. The record fields are guarded
// by the topic mutex; refs is atomic and counts the table, the loop box and the changed list.
@(private)
Ws_Presence_Entry :: struct {
	refs:       int, // Atomic.
	allocator:  mem.Allocator,
	id:         u64,
	loop:       ^Ws_Loop,
	info:       ^Ws_Topic_Info,
	pres:       ^Ws_Presence_Info, // The presence state that owns this entry; set at install.
	record:     ^Ws_Presence_Record, // Current value; guarded by the topic mutex.
	sent_rec:   ^Ws_Presence_Record, // Last value the members were told; nil: never told.
	changed_at: int, // Its place in the changed list plus one; 0 when it is not there.
}

// Ws_Presence_Info is everything presence keeps for one topic. One flush at a time coalesces the
// changes since the sent records. All fields are guarded by the topic mutex except refs and
// need_list, which only loop threads adjust atomically from their box states.
@(private)
Ws_Presence_Info :: struct {
	refs:        int, // Atomic: the topic, in-flight flights and armed wakes.
	allocator:   mem.Allocator,
	info:        ^Ws_Topic_Info,
	next_id:     u64,
	seq:         u64,
	entries:     [dynamic]^Ws_Presence_Entry, // Always in id order; ids only grow.
	changed:     [dynamic]^Ws_Presence_Entry, // Entries whose record differs from sent_rec; nil where one left.
	left:        [dynamic]u64,                  // Ids that left after they were told.
	need_list:   int,                           // Atomic count of New and Fresh boxes.
	resync:      bool,                          // The next full flush sends everybody the list.
	over:        bool,                          // The last snapshot ran over the list limit.
	count_dirty: bool,                          // A join or leave happened since the last count.
	flushing:    bool,
	pending:     bool,
	timer_armed: bool,
	timer:       loop.Timer,                    // The one armed flush timer; loop thread of wake_loop.
	wake_loop:   ^Ws_Loop,                      // The loop the timer runs on; set while armed.
	wake_next:   ^Ws_Presence_Info,             // Next armed presence state of wake_loop.
	last_flush:  time.Tick,
	last_valid:  bool,
	snap_recs:   [dynamic]^Ws_Presence_Record,
	snap_entries: [dynamic]^Ws_Presence_Entry,
	snap_changed: [dynamic]^Ws_Presence_Entry,
	snap_parts:  [dynamic]^Ws_Topic_Part,
	diff_joined: [dynamic]^Ws_Presence_Record,
	diff_changed: [dynamic]^Ws_Presence_Record,
	diff_left:   [dynamic]u64,
}

// Ws_Presence_Box is the loop-side half of one presence membership, linked in its part list.
@(private)
Ws_Presence_Box :: struct {
	entry:      ^Ws_Presence_Entry,
	member:     ^Ws_Topic_Member,
	info:       ^Ws_Topic_Info,
	state:      Ws_Presence_State, // Loop thread only.
	you_pending: bool,             // The you frame was refused or not sent yet.
	next:       ^Ws_Presence_Box,
	prev:       ^Ws_Presence_Box,
}

// Ws_Presence_Mode tells what one flush flight carries to its loops.
@(private)
Ws_Presence_Mode :: enum u8 {
	Change,
	List_All,
	Count,
}

// Ws_Presence_Flight is one presence flush in flight: shared frames and one inline job per loop.
@(private)
Ws_Presence_Flight :: struct {
	refs:         int,
	allocator:    mem.Allocator,
	info:         ^Ws_Topic_Info,
	pres:         ^Ws_Presence_Info,
	seq:          u64,
	mode:         Ws_Presence_Mode,
	change_frame: ^Ws_Frame_Data,
	list_frame:   ^Ws_Frame_Data,
	count_frame:  ^Ws_Frame_Data,
	count:        int,
	jobs:         []Ws_Job,
	parts:        []^Ws_Topic_Part,
	_block:       []u8,
}

// ws_presence_record_new makes one immutable record, cloning user and me.
@(private, require_results)
ws_presence_record_new :: proc(allocator: mem.Allocator, id: u64, user: string, me: string) -> ^Ws_Presence_Record {
	user_copy, uerr := strings.clone(user, allocator)
	if uerr != nil {
		return nil
	}
	me_copy, merr := strings.clone(me, allocator)
	if merr != nil {
		if len(user_copy) > 0 {
			delete(user_copy, allocator)
		}
		return nil
	}
	rec, rerr := new(Ws_Presence_Record, allocator)
	if rerr != nil || rec == nil {
		if len(user_copy) > 0 {
			delete(user_copy, allocator)
		}
		if len(me_copy) > 0 {
			delete(me_copy, allocator)
		}
		return nil
	}
	rec^ = Ws_Presence_Record{refs = 1, allocator = allocator, id = id, user = user_copy, me = me_copy}
	return rec
}

// ws_presence_record_acquire takes one reference of a record.
@(private)
ws_presence_record_acquire :: proc(rec: ^Ws_Presence_Record) {
	if rec != nil {
		sync.atomic_add_explicit(&rec.refs, 1, .Relaxed)
	}
}

// ws_presence_record_release drops one reference, freeing the record at the last one.
@(private)
ws_presence_record_release :: proc(rec: ^Ws_Presence_Record) {
	if rec == nil {
		return
	}
	left := sync.atomic_add_explicit(&rec.refs, -1, .Acq_Rel)
	if left != 1 {
		return
	}
	allocator := rec.allocator
	if len(rec.user) > 0 {
		delete(rec.user, allocator)
	}
	if len(rec.me) > 0 {
		delete(rec.me, allocator)
	}
	free(rec, allocator)
}

// ws_presence_entry_acquire takes one reference of an entry. The caller holds a live one already.
@(private)
ws_presence_entry_acquire :: proc(entry: ^Ws_Presence_Entry) {
	if entry != nil {
		sync.atomic_add_explicit(&entry.refs, 1, .Relaxed)
	}
}

// ws_presence_entry_release drops one reference, freeing the entry at the last one. A record the
// remover already took out is nil here and is not released again.
@(private)
ws_presence_entry_release :: proc(entry: ^Ws_Presence_Entry) {
	if entry == nil {
		return
	}
	left := sync.atomic_add_explicit(&entry.refs, -1, .Acq_Rel)
	if left != 1 {
		return
	}
	allocator := entry.allocator
	if entry.record != nil {
		ws_presence_record_release(entry.record)
		entry.record = nil
	}
	if entry.sent_rec != nil {
		ws_presence_record_release(entry.sent_rec)
		entry.sent_rec = nil
	}
	free(entry, allocator)
}

// ws_presence_pres_acquire takes one reference of a presence state.
@(private)
ws_presence_pres_acquire :: proc(pres: ^Ws_Presence_Info) {
	if pres != nil {
		sync.atomic_add_explicit(&pres.refs, 1, .Relaxed)
	}
}

// ws_presence_pres_release drops one reference; the last one frees the state and its snapshots.
@(private)
ws_presence_pres_release :: proc(pres: ^Ws_Presence_Info) {
	if pres == nil {
		return
	}
	left := sync.atomic_add_explicit(&pres.refs, -1, .Acq_Rel)
	if left != 1 {
		return
	}
	allocator := pres.allocator
	for entry in pres.entries {
		ws_presence_entry_release(entry)
	}
	for entry in pres.changed {
		ws_presence_entry_release(entry)
	}
	delete(pres.entries)
	delete(pres.changed)
	delete(pres.left)
	delete(pres.snap_recs)
	delete(pres.snap_entries)
	delete(pres.snap_changed)
	delete(pres.snap_parts)
	delete(pres.diff_joined)
	delete(pres.diff_changed)
	delete(pres.diff_left)
	free(pres, allocator)
}

// ws_presence_new makes one empty presence state holding the topic reference.
@(private, require_results)
ws_presence_new :: proc(info: ^Ws_Topic_Info) -> ^Ws_Presence_Info {
	if info == nil {
		return nil
	}
	pres, perr := new(Ws_Presence_Info, info.allocator)
	if perr != nil || pres == nil {
		return nil
	}
	pres^ = Ws_Presence_Info{
		refs = 1, allocator = info.allocator, info = info, next_id = 1,
		entries = make([dynamic]^Ws_Presence_Entry, 0, 0, info.allocator),
		changed = make([dynamic]^Ws_Presence_Entry, 0, 0, info.allocator),
		left = make([dynamic]u64, 0, 0, info.allocator),
		snap_recs = make([dynamic]^Ws_Presence_Record, 0, 0, info.allocator),
		snap_entries = make([dynamic]^Ws_Presence_Entry, 0, 0, info.allocator),
		snap_changed = make([dynamic]^Ws_Presence_Entry, 0, 0, info.allocator),
		snap_parts = make([dynamic]^Ws_Topic_Part, 0, 0, info.allocator),
		diff_joined = make([dynamic]^Ws_Presence_Record, 0, 0, info.allocator),
		diff_changed = make([dynamic]^Ws_Presence_Record, 0, 0, info.allocator),
		diff_left = make([dynamic]u64, 0, 0, info.allocator),
	}
	return pres
}

// ws_presence_load reads the presence state of a topic. Acquire pairs with the Release store that
// installs it, so a lock-free reader also sees its fields.
@(private)
ws_presence_load :: #force_inline proc "contextless" (info: ^Ws_Topic_Info) -> ^Ws_Presence_Info {
	return sync.atomic_load_explicit(&info.presence, .Acquire)
}

// ws_presence_store installs pres on info. The caller holds the topic mutex.
@(private)
ws_presence_store :: #force_inline proc(info: ^Ws_Topic_Info, pres: ^Ws_Presence_Info) {
	sync.atomic_store_explicit(&info.presence, pres, .Release)
}

// ws_presence_holder_take takes one registry holder of info, keeping it alive for a wake.
@(private)
ws_presence_holder_take :: proc(info: ^Ws_Topic_Info) {
	if info == nil || info.state == nil {
		return
	}
	sync.mutex_lock(&info.state.topics_mu)
	info.holders += 1
	sync.mutex_unlock(&info.state.topics_mu)
}

// ws_presence_entry_index finds the place of id in the sorted entries by binary search.
@(private)
ws_presence_entry_index :: proc(pres: ^Ws_Presence_Info, id: u64) -> (int, bool) {
	if pres == nil {
		return 0, false
	}
	lo, hi := 0, len(pres.entries)
	for lo < hi {
		mid := (lo + hi) / 2
		if pres.entries[mid].id < id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(pres.entries) && pres.entries[lo].id == id {
		return lo, true
	}
	return lo, false
}

// ws_presence_entry_find returns the entry of id in pres, or nil. The caller holds the topic mutex.
@(private)
ws_presence_entry_find :: proc(pres: ^Ws_Presence_Info, id: u64) -> ^Ws_Presence_Entry {
	idx, found := ws_presence_entry_index(pres, id)
	if !found {
		return nil
	}
	return pres.entries[idx]
}

// ws_presence_changed_drop takes one entry out of the changed list. The caller holds the mutex
// and releases the changed reference when this returns true.
@(private)
ws_presence_changed_drop :: proc(pres: ^Ws_Presence_Info, entry: ^Ws_Presence_Entry) -> bool {
	if entry.changed_at == 0 {
		return false
	}
	pres.changed[entry.changed_at - 1] = nil
	entry.changed_at = 0
	return true
}

// ws_presence_need_add adjusts the count of members that need a list. Loop threads adjust it from
// their box states, Relaxed because each box is owned by one loop and the flush only reads a sum.
@(private)
ws_presence_need_add :: #force_inline proc(pres: ^Ws_Presence_Info, delta: int) {
	if pres != nil && delta != 0 {
		sync.atomic_add_explicit(&pres.need_list, delta, .Relaxed)
	}
}

// ws_presence_box_link pushes a box at the head of the box list of its part.
@(private)
ws_presence_box_link :: proc(part: ^Ws_Topic_Part, box: ^Ws_Presence_Box) {
	if part == nil || box == nil {
		return
	}
	box.next = part.pres_head
	box.prev = nil
	if box.next != nil {
		box.next.prev = box
	}
	part.pres_head = box
}

// ws_presence_box_unlink takes a box out of its part list; a running walk moves past it.
@(private)
ws_presence_box_unlink :: proc(part: ^Ws_Topic_Part, box: ^Ws_Presence_Box) {
	if part == nil || box == nil {
		return
	}
	if part.pres_walk == box {
		part.pres_walk = box.next
	}
	if box.prev != nil {
		box.prev.next = box.next
	} else if part.pres_head == box {
		part.pres_head = box.next
	}
	if box.next != nil {
		box.next.prev = box.prev
	}
	box.next = nil
	box.prev = nil
}

// ws_presence_walk_next returns the current box of a running delivery and steps past it. A send
// callback may close or move any connection between two steps, also the box being sent to.
@(private)
ws_presence_walk_next :: proc(part: ^Ws_Topic_Part) -> ^Ws_Presence_Box {
	if part == nil || part.pres_walk == nil {
		return nil
	}
	box := part.pres_walk
	part.pres_walk = box.next
	return box
}

// ws_presence_visited_n counts the boxes delivery visited; only tests increment it.
@(private)
ws_presence_visited_n: int
