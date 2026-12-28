// One caller-owned command, its timeout timer, and result delivery.
package redis_store

import "core:strconv"
import redis "onaz:db/redis"
import "onaz:net/loop"

// Result is the outcome passed to a command callback.
// .Ok owns the reply. .Timeout, .Closed, .Full and .Bad_Reply carry an empty reply.
Result :: enum u8 {
	Ok,
	Timeout,
	Closed,
	Full,
	Bad_Reply,
}

@(private)
Cmd_State :: enum u8 {
	Idle,
	Waiting,
	Sending,
	Sent,
	Deferred,
	Dying,
}

// Command is owned by the caller and must stay in place until its callback
// runs or it is cancelled. The zero value is ready to use.
// Memory: caller-owned; the package writes its fields while the command runs. Leave them alone after command_send.
Command :: struct {
	state:          Cmd_State,
	client:         ^Client,
	home:           ^loop.Loop,
	slot_index:     int,
	entry_index:    int,
	done:           proc(cmd: ^Command, result: Result, reply: ^redis.Owned_Reply, user_data: rawptr),
	user_data:      rawptr,
	timer:          loop.Timer,
	result_pending: Result,
	byte_off:       int,
	byte_len:       int,
	counted:        bool,
	link_next:      ^Command,
	link_prev:      ^Command,
}

// command_send queues one command without blocking and never runs done inside this call.
// Args from first_key for key_count places always get the prefix. Nothing is guessed from the command name.
// Fails: false means the command was not taken and done will not run. A taken command may later get Full.
// Memory: args are copied out in this call; they may be freed after it returns.
// Thread: loop thread. Use: if !redis_store.command_send(client, &cmd, args, done, data) { ... }
@(require_results)
command_send :: proc(
	c: ^Client,
	cmd: ^Command,
	args: []string,
	done: proc(cmd: ^Command, result: Result, reply: ^redis.Owned_Reply, user_data: rawptr),
	user_data: rawptr,
	first_key := 1,
	key_count := 1,
) -> bool {
	if c == nil || cmd == nil || done == nil {
		return false
	}
	if cmd.state != .Idle {
		return false
	}
	if len(args) == 0 {
		return defer_cmd(c, cmd, c.home, done, user_data, .Bad_Reply)
	}
	if c.destroying {
		return defer_cmd(nil, cmd, c.home, done, user_data, .Closed)
	}
	if c.outstanding >= effective_max_waiting(c.store) {
		return defer_cmd(c, cmd, c.home, done, user_data, .Full)
	}
	slot := choose_slot(c)
	off, length, ok := encode_command(c, slot, args, first_key, key_count)
	if !ok {
		return defer_cmd(c, cmd, c.home, done, user_data, .Bad_Reply)
	}
	cmd.state = .Waiting
	cmd.client = c
	cmd.home = c.home
	cmd.slot_index = slot.index
	cmd.entry_index = -1
	cmd.done = done
	cmd.user_data = user_data
	cmd.result_pending = .Ok
	cmd.byte_off = off
	cmd.byte_len = length
	cmd.counted = true
	cmd.link_next = nil
	cmd.link_prev = nil
	cmd.timer = loop.Timer{run = cmd_timer_run, data = cmd}
	list_append(&slot.wait_head, &slot.wait_tail, cmd)
	c.outstanding += 1
	if err := loop.timer_start(c.home, &cmd.timer, effective_timeout_ms(c.store)); err != .None {
		list_unlink(&slot.wait_head, &slot.wait_tail, cmd)
		c.outstanding -= 1
		cmd.counted = false
		buffer_mark_dead(slot, cmd)
		cmd_take(cmd)
		return false
	}
	stat_add(&c.store.stat_commands)
	slot_after_send(slot)
	return true
}

// command_cancel stops a command so its callback never runs. A sent command
// gets a discard place, so its late reply cannot reach another command.
// Memory: after this call the caller may reuse or free the Command.
// Thread: loop thread of the client that owns the command. Use: redis_store.command_cancel(&cmd)
command_cancel :: proc(cmd: ^Command) {
	if cmd == nil {
		return
	}
	switch cmd.state {
	case .Idle:
		return
	case .Deferred:
		cmd_stop_timer(cmd)
		if cmd.client != nil {
			list_unlink(&cmd.client.pending_head, &cmd.client.pending_tail, cmd)
		}
		cmd_take(cmd)
	case .Waiting:
		client := cmd.client
		if client == nil {
			cmd_take(cmd)
			return
		}
		slot := &client.slots[cmd.slot_index]
		cmd_stop_timer(cmd)
		list_unlink(&slot.wait_head, &slot.wait_tail, cmd)
		buffer_mark_dead(slot, cmd)
		cmd_release_count(client, cmd)
		cmd_take(cmd)
	case .Sending:
		client := cmd.client
		if client == nil {
			cmd_take(cmd)
			return
		}
		slot := &client.slots[cmd.slot_index]
		cmd_stop_timer(cmd)
		list_unlink(&slot.batch_head, &slot.batch_tail, cmd)
		if slot.batch_count > 0 {
			slot.batch_count -= 1
		}
		buffer_mark_dead(slot, cmd)
		cmd_release_count(client, cmd)
		cmd_take(cmd)
	case .Sent:
		client := cmd.client
		if client == nil {
			cmd_take(cmd)
			return
		}
		slot := &client.slots[cmd.slot_index]
		cmd_stop_timer(cmd)
		if cmd.entry_index >= 0 && cmd.entry_index < slot.entries_len {
			slot.entries[cmd.entry_index].cmd = nil
		}
		cmd_release_count(client, cmd)
		cmd_take(cmd)
	case .Dying:
		client := cmd.client
		if client != nil {
			list_unlink(&client.dying_head, &client.dying_tail, cmd)
		}
		cmd_take(cmd)
	}
}

// defer_cmd queues a result for the next loop turn through the command timer.
@(private)
defer_cmd :: proc(
	c: ^Client,
	cmd: ^Command,
	home: ^loop.Loop,
	done: proc(cmd: ^Command, result: Result, reply: ^redis.Owned_Reply, user_data: rawptr),
	user_data: rawptr,
	result: Result,
) -> bool {
	cmd.state = .Deferred
	cmd.client = c
	cmd.home = home
	cmd.slot_index = -1
	cmd.entry_index = -1
	cmd.done = done
	cmd.user_data = user_data
	cmd.result_pending = result
	cmd.byte_off = 0
	cmd.byte_len = 0
	cmd.counted = false
	cmd.link_next = nil
	cmd.link_prev = nil
	cmd.timer = loop.Timer{run = cmd_timer_run, data = cmd}
	if c != nil {
		list_append(&c.pending_head, &c.pending_tail, cmd)
	}
	if err := loop.timer_start(home, &cmd.timer, 0); err != .None {
		if c != nil {
			list_unlink(&c.pending_head, &c.pending_tail, cmd)
		}
		cmd^ = {}
		return false
	}
	return true
}

// cmd_timer_run handles one command timeout or one deferred result.
@(private)
cmd_timer_run :: proc(l: ^loop.Loop, t: ^loop.Timer) {
	cmd := cast(^Command)t.data
	if cmd == nil {
		return
	}
	zero: redis.Owned_Reply
	switch cmd.state {
	case .Deferred:
		result := cmd.result_pending
		if cmd.client != nil {
			list_unlink(&cmd.client.pending_head, &cmd.client.pending_tail, cmd)
		}
		cmd_finish(cmd, result, &zero)
	case .Waiting, .Sending:
		client := cmd.client
		if client == nil {
			cmd_finish(cmd, .Timeout, &zero)
			return
		}
		slot := &client.slots[cmd.slot_index]
		if cmd.state == .Waiting {
			list_unlink(&slot.wait_head, &slot.wait_tail, cmd)
		} else {
			list_unlink(&slot.batch_head, &slot.batch_tail, cmd)
			if slot.batch_count > 0 {
				slot.batch_count -= 1
			}
		}
		stat_add(&client.store.stat_timeouts)
		cmd_release_count(client, cmd)
		buffer_mark_dead(slot, cmd)
		cmd_finish(cmd, .Timeout, &zero)
	case .Sent:
		client := cmd.client
		if client == nil {
			cmd_finish(cmd, .Timeout, &zero)
			return
		}
		slot := &client.slots[cmd.slot_index]
		if cmd.entry_index >= 0 && cmd.entry_index < slot.entries_len {
			slot.entries[cmd.entry_index].cmd = nil
		}
		stat_add(&client.store.stat_timeouts)
		cmd_release_count(client, cmd)
		cmd_finish(cmd, .Timeout, &zero)
	case .Idle, .Dying:
		return
	}
}

// cmd_stop_timer stops the command timer if the command has a loop.
@(private)
cmd_stop_timer :: proc(cmd: ^Command) {
	if cmd != nil && cmd.home != nil {
		loop.timer_stop(cmd.home, &cmd.timer)
	}
}

// cmd_release_count frees the waiting place of an accepted command once.
@(private)
cmd_release_count :: proc(c: ^Client, cmd: ^Command) {
	if c != nil && cmd.counted {
		if c.outstanding > 0 {
			c.outstanding -= 1
		}
		cmd.counted = false
	}
}

// cmd_take detaches a command and returns its callback and user data.
@(private)
cmd_take :: proc(cmd: ^Command) -> (done: proc(cmd: ^Command, result: Result, reply: ^redis.Owned_Reply, user_data: rawptr), user_data: rawptr) {
	done = cmd.done
	user_data = cmd.user_data
	cmd.state = .Idle
	cmd.client = nil
	cmd.home = nil
	cmd.slot_index = -1
	cmd.entry_index = -1
	cmd.done = nil
	cmd.user_data = nil
	cmd.result_pending = .Ok
	cmd.byte_off = 0
	cmd.byte_len = 0
	cmd.counted = false
	cmd.link_next = nil
	cmd.link_prev = nil
	cmd.timer = {}
	return
}

// cmd_finish runs a command callback. Nothing is read from the command
// after the callback returns, so the callback may reuse or free it.
@(private)
cmd_finish :: proc(cmd: ^Command, result: Result, reply: ^redis.Owned_Reply) {
	done, user_data := cmd_take(cmd)
	if done != nil {
		done(cmd, result, reply, user_data)
	}
}

// drain_dying runs every queued closing callback in order.
@(private)
drain_dying :: proc(c: ^Client) {
	for c.dying_head != nil {
		cmd := list_pop_head(&c.dying_head, &c.dying_tail)
		if cmd == nil {
			return
		}
		result := cmd.result_pending
		zero: redis.Owned_Reply
		cmd_finish(cmd, result, &zero)
	}
}

// list_append puts a command at the tail of a doubly linked list.
@(private)
list_append :: proc(head, tail: ^^Command, cmd: ^Command) {
	cmd.link_next = nil
	cmd.link_prev = tail^
	if tail^ != nil {
		tail^.link_next = cmd
	} else {
		head^ = cmd
	}
	tail^ = cmd
}

// list_unlink removes a command from a doubly linked list.
@(private)
list_unlink :: proc(head, tail: ^^Command, cmd: ^Command) {
	if cmd.link_prev != nil {
		cmd.link_prev.link_next = cmd.link_next
	} else {
		head^ = cmd.link_next
	}
	if cmd.link_next != nil {
		cmd.link_next.link_prev = cmd.link_prev
	} else {
		tail^ = cmd.link_prev
	}
	cmd.link_next = nil
	cmd.link_prev = nil
}

// list_pop_head removes and returns the head of a doubly linked list.
@(private)
list_pop_head :: proc(head, tail: ^^Command) -> ^Command {
	cmd := head^
	if cmd == nil {
		return nil
	}
	head^ = cmd.link_next
	if head^ != nil {
		head^.link_prev = nil
	} else {
		tail^ = nil
	}
	cmd.link_next = nil
	cmd.link_prev = nil
	return cmd
}

// encode_command encodes one RESP command with key prefixes into a slot
// buffer. Bounds: the buffer is reserved for the checked total first, and
// every write below stays inside that total.
@(private)
encode_command :: proc(c: ^Client, slot: ^Slot, args: []string, first_key: int, key_count: int) -> (off: int, length: int, ok: bool) {
	if first_key < 0 || key_count < 0 || first_key > len(args) || key_count > len(args) - first_key {
		return 0, 0, false
	}
	prefix := effective_prefix(c.store)
	buf := &slot.out_buf
	off = len(buf^)
	bound: i64 = i64(off) + 32 + i64(len(args)) * 24
	for i in 0 ..< len(args) {
		n := i64(len(args[i]))
		if n > i64(max(int)) - bound {
			return 0, 0, false
		}
		bound += n
		if i >= first_key && i < first_key + key_count {
			pn := i64(len(prefix))
			if pn > i64(max(int)) - bound {
				return 0, 0, false
			}
			bound += pn
		}
	}
	if bound > i64(max(int)) {
		return 0, 0, false
	}
	if int(bound) > cap(buf^) {
		if rerr := non_zero_reserve(buf, int(bound)); rerr != nil {
			return 0, 0, false
		}
	}
	out := raw_data(buf^)
	pos := off
	pos = put_byte(out, pos, '*')
	pos = put_u64(out, pos, u64(len(args)))
	pos = put_crlf(out, pos)
	for i in 0 ..< len(args) {
		arg := args[i]
		use_prefix := i >= first_key && i < first_key + key_count
		total := len(arg)
		if use_prefix {
			total += len(prefix)
		}
		pos = put_byte(out, pos, '$')
		pos = put_u64(out, pos, u64(total))
		pos = put_crlf(out, pos)
		if use_prefix {
			pos = put_str(out, pos, prefix)
		}
		pos = put_str(out, pos, arg)
		pos = put_crlf(out, pos)
	}
	if rerr := non_zero_resize(buf, pos); rerr != nil {
		return 0, 0, false
	}
	return off, pos - off, true
}

// put_byte writes one byte at pos and returns the next position.
@(private)
put_byte :: #force_inline proc(out: [^]u8, pos: int, b: u8) -> int {
	out[pos] = b
	return pos + 1
}

// put_crlf writes a line ending at pos and returns the next position.
@(private)
put_crlf :: #force_inline proc(out: [^]u8, pos: int) -> int {
	out[pos] = '\r'
	out[pos + 1] = '\n'
	return pos + 2
}

// put_str copies a string at pos and returns the next position.
@(private)
put_str :: #force_inline proc(out: [^]u8, pos: int, s: string) -> int {
	if len(s) > 0 {
		copy(out[pos:pos + len(s)], transmute([]u8)s)
	}
	return pos + len(s)
}

// put_u64 writes a decimal value at pos and returns the next position.
@(private)
put_u64 :: proc(out: [^]u8, pos: int, v: u64) -> int {
	tmp: [32]u8
	s := strconv.write_int(tmp[:], i64(v), 10)
	return put_str(out, pos, s)
}

// eq_ci compares two strings with ASCII case folding.
@(private)
eq_ci :: #force_inline proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca := a[i]
		cb := b[i]
		if ca >= 'a' && ca <= 'z' {
			ca -= 32
		}
		if cb >= 'a' && cb <= 'z' {
			cb -= 32
		}
		if ca != cb {
			return false
		}
	}
	return true
}

