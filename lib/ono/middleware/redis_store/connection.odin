// The per-loop client: lazy connections, pipelined flush, and reconnect waits.
package redis_store

import "core:mem"
import "core:sync"
import "core:time"
import redis "onaz:db/redis"
import "onaz:net/loop"

@(private)
SEND_BASE :: 4096
@(private)
SEED_COUNTER: u64

@(private)
Conn_State :: enum u8 {
	Idle,
	Connecting,
	Ready,
	Backoff,
}

// Client holds the connections of one loop. The caller owns it.
// Memory: freed by client_destroy. Thread: its loop thread only; all client calls run there.
// See: client_create, client_destroy, command_send
Client :: struct {
	store:         ^Store,
	home:          ^loop.Loop,
	allocator:     mem.Allocator,
	slots:         []Slot,
	next_slot:     int,
	outstanding:   int,
	kick_timer:    loop.Timer,
	kick_on:       bool,
	pending_head:  ^Command,
	pending_tail:  ^Command,
	dying_head:    ^Command,
	dying_tail:    ^Command,
	destroying:    bool,
	rng:           u64,
}

@(private)
Entry :: struct {
	cmd:    ^Command,
	prev:   int,
	next:   int,
	in_use: bool,
}

// Slot is one connection of a client, with its queues and buffers.
// Leave its fields alone: only the client on its loop thread touches them.
Slot :: struct {
	client:         ^Client,
	index:          int,
	conn:           redis.Async_Conn,
	state:          Conn_State,
	failed_handled: bool,
	attempted:      bool,
	fail_streak:    int,
	has_retry:      bool,
	retry_at:       time.Tick,
	timer:          loop.Timer,
	wait_head:      ^Command,
	wait_tail:      ^Command,
	batch_head:     ^Command,
	batch_tail:     ^Command,
	batch_count:    int,
	inflight_head:  int,
	inflight_tail:  int,
	inflight_count: int,
	entries:        []Entry,
	entries_len:    int,
	free_head:      int,
	out_buf:        [dynamic]u8,
	out_dead:       int,
}

// client_create makes a client without opening any connection.
// The first command starts the first connection attempt.
// Fails: nil and false for a nil store or loop, or out of memory.
// Memory: the caller owns the client; free it with client_destroy.
// Thread: the loop thread of l. Use: client, ok := redis_store.client_create(&store, &l, context.allocator)
client_create :: proc(s: ^Store, l: ^loop.Loop, allocator: mem.Allocator = context.allocator) -> (^Client, bool) {
	if s == nil || l == nil {
		return nil, false
	}
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	c, cerr := new(Client, alloc)
	if cerr != nil || c == nil {
		return nil, false
	}
	n := effective_connections(s)
	slots, serr := make([]Slot, n, alloc)
	if serr != nil {
		free(c, alloc)
		return nil, false
	}
	seed := sync.atomic_add_explicit(&SEED_COUNTER, 1, .Relaxed)
	rng := u64(seed+1) * 0x2545F4914F6CDD1D
	rng ~= u64(uintptr(rawptr(c)) >> 4)
	rng ~= 0x9E3779B97F4A7C15
	c^ = Client{
		store      = s,
		home       = l,
		allocator  = alloc,
		slots      = slots,
		kick_timer = loop.Timer{run = kick_run, data = c},
		rng        = rng,
	}
	for i in 0 ..< n {
		slot := &c.slots[i]
		slot.client = c
		slot.index = i
		slot.state = .Idle
		slot.failed_handled = true
		slot.inflight_head = -1
		slot.inflight_tail = -1
		slot.free_head = -1
		slot.timer = loop.Timer{run = slot_timer_run, data = slot}
	}
	return c, true
}

// client_destroy closes every connection.
// Every waiting command gets its callback with Closed before memory is freed.
// Memory: frees the client and its buffers. Thread: loop thread, outside command callbacks.
// Use: redis_store.client_destroy(client)
client_destroy :: proc(c: ^Client) {
	if c == nil || c.destroying {
		return
	}
	c.destroying = true
	loop.timer_stop(c.home, &c.kick_timer)
	c.kick_on = false
	for i in 0 ..< len(c.slots) {
		loop.timer_stop(c.home, &c.slots[i].timer)
	}
	for c.pending_head != nil {
		cmd := list_pop_head(&c.pending_head, &c.pending_tail)
		cmd_stop_timer(cmd)
		cmd.state = .Dying
		cmd.result_pending = .Closed
		cmd.counted = false
		list_append(&c.dying_head, &c.dying_tail, cmd)
	}
	for i in 0 ..< len(c.slots) {
		slot := &c.slots[i]
		if slot.conn.state != .Uninitialized {
			redis.async_destroy(&slot.conn)
		}
		for slot.wait_head != nil {
			cmd := list_pop_head(&slot.wait_head, &slot.wait_tail)
			cmd_stop_timer(cmd)
			cmd_release_count(c, cmd)
			cmd.state = .Dying
			cmd.result_pending = .Closed
			list_append(&c.dying_head, &c.dying_tail, cmd)
		}
		for slot.batch_head != nil {
			cmd := list_pop_head(&slot.batch_head, &slot.batch_tail)
			if slot.batch_count > 0 {
				slot.batch_count -= 1
			}
			cmd_stop_timer(cmd)
			cmd_release_count(c, cmd)
			cmd.state = .Dying
			cmd.result_pending = .Closed
			list_append(&c.dying_head, &c.dying_tail, cmd)
		}
		for slot.inflight_head != -1 {
			idx := slot.inflight_head
			cmd := slot.entries[idx].cmd
			next := slot.entries[idx].next
			slot.inflight_head = next
			if next == -1 {
				slot.inflight_tail = -1
			}
			if slot.inflight_count > 0 {
				slot.inflight_count -= 1
			}
			slot.entries[idx].cmd = nil
			if cmd != nil {
				cmd_stop_timer(cmd)
				cmd_release_count(c, cmd)
				cmd.state = .Dying
				cmd.result_pending = .Closed
				list_append(&c.dying_head, &c.dying_tail, cmd)
			}
		}
	}
	drain_dying(c)
	for i in 0 ..< len(c.slots) {
		slot := &c.slots[i]
		if raw_data(slot.out_buf) != nil {
			delete(slot.out_buf)
		}
		if raw_data(slot.entries) != nil {
			delete(slot.entries, c.allocator)
		}
	}
	alloc := c.allocator
	if raw_data(c.slots) != nil {
		delete(c.slots, alloc)
	}
	free(c, alloc)
}

// choose_slot picks a ready slot first, then connecting, idle, and backing
// off slots. The start point rotates, so load spreads over ready slots.
@(private)
choose_slot :: proc(c: ^Client) -> ^Slot {
	n := len(c.slots)
	start := c.next_slot % n
	c.next_slot = (start + 1) % n
	want := [4]Conn_State{.Ready, .Connecting, .Idle, .Backoff}
	for pass in 0 ..< 4 {
		for i in 0 ..< n {
			slot := &c.slots[(start + i) % n]
			if slot.state == want[pass] {
				return slot
			}
		}
	}
	return &c.slots[start]
}

// slot_after_send makes sure a slot with a new waiting command will be
// connected or flushed on a later loop turn, never inside the send call.
@(private)
slot_after_send :: proc(slot: ^Slot) {
	c := slot.client
	switch slot.state {
	case .Ready:
		schedule_kick(c)
	case .Connecting:
	case .Idle:
		if retry_due(slot) {
			schedule_kick(c)
		} else {
			slot.state = .Backoff
			slot_arm_backoff(slot)
		}
	case .Backoff:
		if !loop.timer_active(&slot.timer) {
			slot_arm_backoff(slot)
		}
	}
}

// schedule_kick asks for one flush at the next loop turn.
@(private)
schedule_kick :: proc(c: ^Client) {
	if c.destroying || c.kick_on {
		return
	}
	if err := loop.timer_start(c.home, &c.kick_timer, 0); err == .None {
		c.kick_on = true
	}
}

// kick_run starts due connections and flushes ready slots in one turn.
@(private)
kick_run :: proc(l: ^loop.Loop, t: ^loop.Timer) {
	c := cast(^Client)t.data
	if c == nil || c.destroying {
		return
	}
	c.kick_on = false
	for i in 0 ..< len(c.slots) {
		slot := &c.slots[i]
		if slot.state == .Idle && slot.wait_head != nil {
			if retry_due(slot) {
				slot_start(slot)
			} else {
				slot.state = .Backoff
				slot_arm_backoff(slot)
			}
		}
		if !c.destroying && slot.state == .Ready && slot.wait_head != nil {
			flush_slot(slot)
		}
	}
}

// slot_timer_run handles a connect limit or a finished reconnect pause.
@(private)
slot_timer_run :: proc(l: ^loop.Loop, t: ^loop.Timer) {
	slot := cast(^Slot)t.data
	if slot == nil || slot.client == nil || slot.client.destroying {
		return
	}
	switch slot.state {
	case .Connecting:
		redis.async_destroy(&slot.conn)
		slot_conn_gone(slot)
	case .Backoff:
		slot.state = .Idle
		if slot.wait_head != nil {
			slot_start(slot)
		}
	case .Idle, .Ready:
		return
	}
}

// slot_start begins one connection attempt from a timer turn. Commands
// already waiting stay queued and are sent after startup succeeds.
@(private)
slot_start :: proc(slot: ^Slot) {
	c := slot.client
	if c.destroying || slot.state == .Connecting || slot.state == .Ready {
		return
	}
	loop.timer_stop(c.home, &slot.timer)
	if slot.attempted {
		stat_add(&c.store.stat_reconnects)
	}
	slot.attempted = true
	slot.failed_handled = false
	slot.state = .Connecting
	if slot.conn.state != .Uninitialized {
		redis.async_destroy(&slot.conn)
	}
	cbs := redis.Async_Callbacks{
		on_connect = on_connect,
		on_reply   = on_reply,
		on_error   = on_error,
		on_close   = on_close,
		user_data  = slot,
	}
	if err := redis.async_connect(&slot.conn, c.home, c.store.options, cbs, c.allocator); err != .None {
		slot_conn_gone(slot)
		return
	}
	_ = loop.timer_start(c.home, &slot.timer, effective_timeout_ms(c.store))
}

// slot_conn_gone records one lost connection once. Sent commands get
// Closed. Unsent commands stay queued for the next connection attempt.
@(private)
slot_conn_gone :: proc(slot: ^Slot) {
	c := slot.client
	if c == nil || c.destroying || slot.failed_handled {
		return
	}
	slot.failed_handled = true
	loop.timer_stop(c.home, &slot.timer)
	stat_add(&c.store.stat_failures)
	slot.fail_streak += 1
	delay := backoff_delay_ms(c, slot)
	slot.retry_at = time.tick_add(time.tick_now(), time.Duration(delay) * time.Millisecond)
	slot.has_retry = true
	for slot.inflight_head != -1 {
		idx := slot.inflight_head
		cmd := slot.entries[idx].cmd
		next := slot.entries[idx].next
		slot.inflight_head = next
		if next == -1 {
			slot.inflight_tail = -1
		}
		if slot.inflight_count > 0 {
			slot.inflight_count -= 1
		}
		entry_free(slot, idx)
		if cmd != nil {
			cmd_stop_timer(cmd)
			cmd_release_count(c, cmd)
			cmd.state = .Dying
			cmd.result_pending = .Closed
			list_append(&c.dying_head, &c.dying_tail, cmd)
		}
	}
	if slot.wait_head != nil {
		slot.state = .Backoff
	} else {
		slot.state = .Idle
	}
	maybe_shrink_entries(slot)
	if slot.state == .Backoff {
		slot_arm_backoff(slot)
	}
	drain_dying(c)
}

// backoff_delay_ms returns the pause before the next attempt: 100 ms,
// doubling to 5 s, plus a small random part that never passes 5 s.
@(private)
backoff_delay_ms :: proc(c: ^Client, slot: ^Slot) -> i64 {
	shift := min(slot.fail_streak - 1, 6)
	if shift < 0 {
		shift = 0
	}
	base := i64(100 << uint(shift))
	if base > 5000 {
		base = 5000
	}
	if c.rng == 0 {
		c.rng = 0x9E3779B97F4A7C15
	}
	c.rng ~= c.rng << 13
	c.rng ~= c.rng >> 7
	c.rng ~= c.rng << 17
	total := base + i64(c.rng % 25)
	if total > 5000 {
		total = 5000
	}
	return total
}

// retry_due tells whether the reconnect pause is over.
@(private)
retry_due :: proc(slot: ^Slot) -> bool {
	if !slot.has_retry {
		return true
	}
	return time.tick_diff(time.tick_now(), slot.retry_at) <= 0
}

// retry_remaining_ms returns the pause left, rounded up to milliseconds.
@(private)
retry_remaining_ms :: proc(slot: ^Slot) -> i64 {
	if !slot.has_retry {
		return 0
	}
	diff := time.tick_diff(time.tick_now(), slot.retry_at)
	if diff <= 0 {
		return 0
	}
	ms := i64(diff / time.Millisecond)
	if diff % time.Millisecond != 0 {
		ms += 1
	}
	return ms
}

// slot_arm_backoff starts the slot timer for the rest of the pause.
@(private)
slot_arm_backoff :: proc(slot: ^Slot) {
	c := slot.client
	if c.destroying {
		return
	}
	_ = loop.timer_start(c.home, &slot.timer, retry_remaining_ms(slot))
}

// flush_slot sends every waiting command of one ready slot in one write.
// A failed write closes the batch with Closed instead of retrying bytes
// that the server may already have seen.
@(private)
flush_slot :: proc(slot: ^Slot) {
	c := slot.client
	if c.destroying || slot.state != .Ready || slot.wait_head == nil {
		return
	}
	if slot.inflight_count > inflight_limit(c) {
		redis.async_destroy(&slot.conn)
		slot.failed_handled = false
		slot_conn_gone(slot)
		return
	}
	batch_bytes := slot_rebuild_buffer(slot)
	count := 0
	for cmd := slot.wait_head; cmd != nil; cmd = cmd.link_next {
		count += 1
	}
	if count == 0 || batch_bytes == 0 {
		return
	}
	slot.batch_head = slot.wait_head
	slot.batch_tail = slot.wait_tail
	slot.batch_count = count
	slot.wait_head = nil
	slot.wait_tail = nil
	for cmd := slot.batch_head; cmd != nil; cmd = cmd.link_next {
		cmd.state = .Sending
	}
	if !entries_reserve(slot, slot.inflight_count + slot.batch_count) {
		slot.wait_head = slot.batch_head
		slot.wait_tail = slot.batch_tail
		slot.batch_head = nil
		slot.batch_tail = nil
		slot.batch_count = 0
		for cmd := slot.wait_head; cmd != nil; cmd = cmd.link_next {
			cmd.state = .Waiting
		}
		redis.async_destroy(&slot.conn)
		slot.failed_handled = false
		slot_conn_gone(slot)
		return
	}
	err := redis.async_send_encoded(&slot.conn, slot.out_buf[:batch_bytes])
	if err == .None {
		clear(&slot.out_buf)
		slot.out_dead = 0
		maybe_shrink_buffer(slot)
		for slot.batch_head != nil {
			cmd := list_pop_head(&slot.batch_head, &slot.batch_tail)
			if slot.batch_count > 0 {
				slot.batch_count -= 1
			}
			idx, aok := entry_alloc(slot)
			if !aok {
				cmd_stop_timer(cmd)
				cmd_release_count(c, cmd)
				cmd.state = .Dying
				cmd.result_pending = .Closed
				list_append(&c.dying_head, &c.dying_tail, cmd)
				continue
			}
			slot.entries[idx].cmd = cmd
			inflight_append(slot, idx)
			cmd.state = .Sent
			cmd.entry_index = idx
			cmd.byte_off = 0
			cmd.byte_len = 0
		}
		drain_dying(c)
		return
	}
	if slot.state == .Ready {
		redis.async_destroy(&slot.conn)
		slot.failed_handled = false
		slot_conn_gone(slot)
	}
	for slot.batch_head != nil {
		cmd := list_pop_head(&slot.batch_head, &slot.batch_tail)
		if slot.batch_count > 0 {
			slot.batch_count -= 1
		}
		slot.out_dead += cmd.byte_len
		cmd_stop_timer(cmd)
		cmd_release_count(c, cmd)
		cmd.state = .Dying
		cmd.result_pending = .Closed
		list_append(&c.dying_head, &c.dying_tail, cmd)
	}
	buffer_maybe_compact(slot)
	drain_dying(c)
}

// inflight_limit bounds sent plus discarded replies kept per slot. A
// server that stops answering recycles its connection past this limit.
@(private)
inflight_limit :: proc(c: ^Client) -> int {
	return max(1024, 2 * effective_max_waiting(c.store))
}

// buffer_mark_dead records a removed command's bytes as dead in the slot
// buffer, then reclaims space when enough dead bytes have gathered. The
// dead >= live rule pays for each compaction copy with bytes that died.
@(private)
buffer_mark_dead :: proc(slot: ^Slot, cmd: ^Command) {
	if slot == nil || cmd == nil || cmd.byte_len <= 0 {
		return
	}
	slot.out_dead += cmd.byte_len
	buffer_maybe_compact(slot)
}

// buffer_maybe_compact drops dead bytes without a flush. With no live
// bytes it clears the buffer; otherwise it waits until dead bytes reach
// the live bytes, so buffer size stays within a small factor of live.
@(private)
buffer_maybe_compact :: proc(slot: ^Slot) {
	if slot == nil || slot.batch_count > 0 || slot.out_dead <= 0 {
		return
	}
	live := len(slot.out_buf) - slot.out_dead
	if live <= 0 {
		clear(&slot.out_buf)
		slot.out_dead = 0
		maybe_shrink_buffer(slot)
		return
	}
	if slot.out_dead < live {
		return
	}
	_ = slot_rebuild_buffer(slot)
	maybe_shrink_buffer(slot)
}

// slot_rebuild_buffer compacts the live waiting segments to the front of
// the slot buffer. Dead segments of cancelled commands are dropped here.
@(private)
slot_rebuild_buffer :: proc(slot: ^Slot) -> int {
	write := 0
	for cmd := slot.wait_head; cmd != nil; cmd = cmd.link_next {
		if cmd.byte_len > 0 && write != cmd.byte_off {
			copy(slot.out_buf[write:write + cmd.byte_len], slot.out_buf[cmd.byte_off:cmd.byte_off + cmd.byte_len])
		}
		cmd.byte_off = write
		write += cmd.byte_len
	}
	if write < len(slot.out_buf) {
		_ = resize(&slot.out_buf, write)
	}
	slot.out_dead = 0
	return write
}

// maybe_shrink_buffer gives back a buffer that a burst made large.
@(private)
maybe_shrink_buffer :: proc(slot: ^Slot) {
	c := slot.client
	if c == nil || cap(slot.out_buf) <= SEND_BASE * 4 {
		return
	}
	if len(slot.out_buf) > cap(slot.out_buf) / 4 {
		return
	}
	target := SEND_BASE
	if len(slot.out_buf) > 0 {
		target = max(SEND_BASE, len(slot.out_buf) * 2)
	}
	nb, err := make([dynamic]u8, 0, target, c.allocator)
	if err != nil {
		return
	}
	if len(slot.out_buf) > 0 {
		if rerr := resize(&nb, len(slot.out_buf)); rerr != nil {
			delete(nb)
			return
		}
		copy(nb[:], slot.out_buf[:])
	}
	old := slot.out_buf
	slot.out_buf = nb
	delete(old)
}

