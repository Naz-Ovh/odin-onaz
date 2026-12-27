package upstream

import "onaz:net/http/parse"
import "onaz:net/loop"

// normalize fills in the defaults. In the result 0 means "off" for the timeouts, max_idle and
// max_waiting, and max_connections is max(int) when it is unlimited.
@(private)
normalize :: proc(o: Options) -> (out: Options) {
	out = o
	out.connect_timeout_ms = fill(o.connect_timeout_ms, DEFAULT_CONNECT_MS)
	out.answer_timeout_ms = fill(o.answer_timeout_ms, DEFAULT_ANSWER_MS)
	out.idle_seconds = fill(o.idle_seconds, DEFAULT_IDLE_SECONDS)
	out.max_idle = fill(o.max_idle, DEFAULT_MAX_IDLE)
	out.max_waiting = fill(o.max_waiting, DEFAULT_MAX_WAITING)
	out.max_connections = o.max_connections
	if o.max_connections == 0 {
		out.max_connections = DEFAULT_MAX_CONNECTIONS
	} else if o.max_connections < 0 {
		out.max_connections = max(int)
	}
	out.max_head_bytes = o.max_head_bytes
	if o.max_head_bytes <= 0 {
		out.max_head_bytes = DEFAULT_MAX_HEAD
	}
	out.max_head_bytes = min(out.max_head_bytes, parse.MAX_HEAD_BYTES)
	return out
}

@(private)
fill :: proc(value, default: int) -> int {
	if value == 0 {
		return default
	}
	return max(value, 0)
}

// client_init prepares a client for the targets and resolves their host names once.
// Targets look like `http://127.0.0.1:3000`, `http://[::1]:80`, `unix:/run/app.sock` or
// `http://name:8080`. `https` returns `.Unsupported_Scheme`. Keep `c` at one address.
@(require_results)
client_init :: proc(
	c: ^Client,
	l: ^loop.Loop,
	targets: []string,
	options := Options{},
	allocator := context.allocator,
) -> Error {
	if c == nil || l == nil || c.lp != nil || len(targets) == 0 || len(targets) > int(max(u16)) {
		return .Invalid
	}
	if loop.ext_capacity(l) < size_of(Conn) {
		return .Invalid
	}
	list, aerr := make([]Target, len(targets), allocator)
	if aerr != nil {
		return .Out_Of_Memory
	}
	for text, i in targets {
		t, err := parse_target(text, allocator)
		if err != .None {
			for j in 0 ..< i {
				target_free(&list[j], allocator)
			}
			delete(list, allocator)
			return err
		}
		t.idle = make([dynamic]loop.Socket, 0, 0, allocator)
		list[i] = t
	}
	life, lerr := new(Life, allocator)
	if lerr != nil {
		for &t in list {
			target_free(&t, allocator)
		}
		delete(list, allocator)
		return .Out_Of_Memory
	}
	life.allocator = allocator
	c^ = Client {
		lp        = l,
		allocator = allocator,
		options   = normalize(options),
		targets   = list,
		life      = life,
	}
	c.ctx = loop.Context {
		ext_size         = size_of(Conn),
		max_backpressure = QUEUE_CAP,
		on_open          = on_open,
		on_writable      = on_writable,
		on_close         = on_close,
		on_end           = on_end,
		on_timeout       = on_timeout,
		on_data          = on_data,
	}
	c.flush.run, c.flush.data = flush_run, c
	idle := c.options.idle_seconds
	// The loop counts its timeout in 4 s ticks and the first one may be short: add one tick.
	if idle > 0 && idle + 4 <= 1020 {
		c.idle_ticks = idle + 4
	} else if idle > 0 {
		c.idle_minutes = min((idle + 59) / 60 + 1, 255)
	}
	return .None
}

// client_destroy ends every exchange with `.Closed`, closes the connections and frees all.
// It may be called inside a callback; the frames below that callback then touch nothing.
client_destroy :: proc(c: ^Client) {
	if c == nil || c.lp == nil || c.closing {
		return
	}
	c.closing = true
	life := c.life
	life.destroyed = true
	loop.timer_stop(c.lp, &c.flush)
	for c.active != nil {
		x := c.active
		err := x.err if x.phase == .Failed else Error.Closed
		cb := x.on_end
		drop_exchange(c, x)
		cb(x, err)
	}
	for &t in c.targets {
		for len(t.idle) > 0 {
			s := pop_idle(&t)
			if conn := conn_of(c.lp, s); conn != nil {
				close_conn(c, conn, s)
			}
		}
		target_free(&t, c.allocator)
	}
	delete(c.targets, c.allocator)
	free_bytes(c.scratch, c.allocator)
	allocator := c.allocator
	c^ = {}
	// Frames of callbacks that still run free the block when the last of them returns.
	if life.depth == 0 {
		free(life, allocator)
	}
}

// client_close_idle closes every kept idle connection and leaves running exchanges alone.
// A server that drains calls it so kept connections do not hold its loop open.
client_close_idle :: proc(c: ^Client) {
	if c == nil || c.lp == nil || c.closing {
		return
	}
	for &t in c.targets {
		for len(t.idle) > 0 {
			s := pop_idle(&t)
			if conn := conn_of(c.lp, s); conn != nil {
				close_conn(c, conn, s)
			}
		}
	}
}

// client_stats counts the connections and exchanges of the client.
client_stats :: proc(c: ^Client) -> (s: Stats) {
	if c == nil || c.lp == nil {
		return
	}
	for &t in c.targets {
		s.connections += t.conns
		s.idle += len(t.idle)
		s.waiting += t.waiting
	}
	for x := c.active; x != nil; x = x.all_next {
		s.active += 1
	}
	return s
}

// scratch_for returns a buffer of n bytes for a request head that is too big for the stack.
@(private, require_results)
scratch_for :: proc(c: ^Client, n: int) -> (buf: []u8, ok: bool) {
	if len(c.scratch) < n {
		free_bytes(c.scratch, c.allocator)
		c.scratch = nil
		data := alloc_bytes(max(n, 2 * STACK_HEAD), c.allocator) or_return
		c.scratch = data
	}
	return c.scratch, true
}

// The emit procedures run a callback of the caller. They return false when the callback
// destroyed the client: the caller of emit must then touch nothing of the client.
@(private)
emit_end :: proc(c: ^Client, x: ^Exchange, err: Error) -> bool {
	life := c.life
	life.depth += 1
	x.on_end(x, err)
	return leave(life)
}

// leave ends a callback frame. It frees the life block when the client is gone and this
// was the last frame.
@(private)
leave :: proc(life: ^Life) -> bool {
	life.depth -= 1
	if !life.destroyed {
		return true
	}
	if life.depth == 0 {
		allocator := life.allocator
		free(life, allocator)
	}
	return false
}

@(private)
emit_head :: proc(c: ^Client, x: ^Exchange, status: int, reason: string, headers: []parse.Header) -> bool {
	if x.on_head == nil {
		return true
	}
	life := c.life
	life.depth += 1
	x.on_head(x, status, reason, headers)
	return leave(life)
}

// emit_head_done runs the end-of-the-head-read callback. It returns false when the callback
// destroyed the client: the caller must then touch nothing of the client.
@(private)
emit_head_done :: proc(c: ^Client, x: ^Exchange) -> bool {
	if x.on_head_done == nil {
		return true
	}
	life := c.life
	life.depth += 1
	x.on_head_done(x)
	return leave(life)
}

@(private)
emit_body :: proc(c: ^Client, x: ^Exchange, data: []u8) -> bool {
	if x.on_body == nil {
		return true
	}
	life := c.life
	life.depth += 1
	x.on_body(x, data)
	return leave(life)
}

@(private)
emit_writable :: proc(c: ^Client, x: ^Exchange) -> bool {
	if x.on_writable == nil {
		return true
	}
	life := c.life
	life.depth += 1
	x.on_writable(x)
	return leave(life)
}

// queue_push appends x to a queue that uses the q links.
@(private)
queue_push :: proc(head, tail: ^^Exchange, x: ^Exchange) {
	x.q_next, x.q_prev = nil, tail^
	if tail^ != nil {
		tail^.q_next = x
	} else {
		head^ = x
	}
	tail^ = x
}

// queue_remove takes x out of a queue that uses the q links.
@(private)
queue_remove :: proc(head, tail: ^^Exchange, x: ^Exchange) {
	if x.q_prev != nil {
		x.q_prev.q_next = x.q_next
	} else {
		head^ = x.q_next
	}
	if x.q_next != nil {
		x.q_next.q_prev = x.q_prev
	} else {
		tail^ = x.q_prev
	}
	x.q_next, x.q_prev = nil, nil
}

@(private)
active_link :: proc(c: ^Client, x: ^Exchange) {
	x.all_prev, x.all_next = nil, c.active
	if c.active != nil {
		c.active.all_prev = x
	}
	c.active = x
}

@(private)
active_unlink :: proc(c: ^Client, x: ^Exchange) {
	if x.all_prev != nil {
		x.all_prev.all_next = x.all_next
	} else {
		c.active = x.all_next
	}
	if x.all_next != nil {
		x.all_next.all_prev = x.all_prev
	}
	x.all_next, x.all_prev = nil, nil
}

// arm_flush runs flush_run at the next turn of the loop.
@(private)
arm_flush :: proc(c: ^Client) {
	if loop.timer_active(&c.flush) {
		return
	}
	err := loop.timer_start(c.lp, &c.flush, 0)
	assert(err == .None, "upstream: a client is used on the thread of its loop only")
}

// flush_run ends the exchanges that failed and wakes those that wait for body room. These
// are kept for a later turn, so no callback runs inside a call of the caller.
@(private)
flush_run :: proc(l: ^loop.Loop, tm: ^loop.Timer) {
	c := cast(^Client)tm.data
	for c.deferred_head != nil {
		x := c.deferred_head
		queue_remove(&c.deferred_head, &c.deferred_tail, x)
		if x.phase == .Failed {
			err := x.err
			t := &c.targets[x.target]
			active_unlink(c, x)
			t.open -= 1
			x.phase = .Idle
			pump(c, t)
			if !emit_end(c, x, err) {
				return
			}
			continue
		}
		x.flags -= {.Writable_Due}
		if .Blocked in x.flags {
			x.flags -= {.Blocked}
			retime(c, x)
			if !emit_writable(c, x) {
				return
			}
		}
	}
}

// clear_buffers frees the memory that an exchange holds for its body and head.
@(private)
clear_buffers :: proc(c: ^Client, x: ^Exchange) {
	free_bytes(x.pending, c.allocator)
	free_bytes(x.head_buf, c.allocator)
	x.pending, x.head_buf, x.head_len = nil, nil, 0
}
