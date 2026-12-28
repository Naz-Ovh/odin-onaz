#+build linux
package main

// Many raw-socket receivers in a few client threads. Each shard thread opens its
// sockets, drains frames while the case sets up, and counts frames in rounds
// started by an epoch counter. The shard thread is the only writer of its
// counters; other threads read the atomic copies. Ordering: the go epoch and
// stop flag use sequential-consistent atomics, so plain fields written before
// an epoch store are visible to the shard thread after its epoch load.

import "core:net"
import "core:sync"
import "core:sys/linux"
import "core:thread"
import "core:time"

// Raw_Totals is one snapshot of all shard counters.
Raw_Totals :: struct {
	opened:       int,
	messages:     i64,
	payload_bytes: i64,
	missed:       i64,
	bad:          i64,
	closed:       i64,
}

// raw_totals_same tells whether two snapshots agree in every field.
raw_totals_same :: proc(a, b: Raw_Totals) -> bool {
	return a.opened == b.opened && a.messages == b.messages && a.payload_bytes == b.payload_bytes && a.missed == b.missed && a.bad == b.bad && a.closed == b.closed
}

// Raw_Client_Cfg fixes the sockets, checks, and round sends of one client set. With path_stride above zero, connection g opens path_prefix followed by g / path_stride.
Raw_Client_Cfg :: struct {
	port:          int,
	path:          string,
	path_prefix:   string,
	path_stride:   int,
	total:         int,
	shards:        int,
	expect_exact:  []u8,
	expect_sub:    string,
	send_frame:    []u8,
	send_every:    int,
	send_rounds:   int,
	send_interval: time.Duration,
	send_burst:    int,
	threshold:     int,
}

// Raw_Shard is the state of one receiver thread and its sockets.
Raw_Shard :: struct {
	conns:         [dynamic]Rx_Conn,
	pollfds:       []linux.Poll_Fd,
	buf:           [16 * 1024]u8,
	port:          int,
	path:          string,
	path_prefix:   string,
	path_stride:   int,
	first_global:  int,
	stride:        int,
	count:         int,
	expect_exact:  []u8,
	expect_sub:    string,
	send_frame:    []u8,
	send_locals:   []int,
	send_rounds:   int,
	send_interval: time.Duration,
	send_burst:    int,
	threshold:     int,
	measure_ms:    int,
	base_messages: []int,
	window_done:   []bool,
	measuring:     bool,
	incomplete:    int,
	opened:        int,
	open_failed:   bool,
	timed_out:     bool,
	send_failed:   bool,
	client_cpu:    f64,
	max_gap:       time.Duration,
	copy_dest:     []int,
	copy_req:      i32,
	copy_done:     sync.Sema,
	stat_messages: i64,
	stat_payload:  i64,
	stat_missed:   i64,
	stat_bad:      i64,
	stat_closed:   i64,
	stat_eof:      i64,
	go_epoch:      i64,
	send_epoch:    i64, // Rises to go_epoch once every shard has its baselines.
	stop_flag:     i32,
	ready_sema:    sync.Sema,
	armed_sema:    sync.Sema,
	done_sema:     sync.Sema,
	quit_sema:     sync.Sema,
}

// Raw_Client_Set owns the shard threads of one case sample.
Raw_Client_Set :: struct {
	shards:  []Raw_Shard,
	threads: []^thread.Thread,
}

// raw_shard_feed feeds wire bytes to one connection and publishes its event counters.
raw_shard_feed :: proc(sh: ^Raw_Shard, idx: int, data: []u8) {
	c := &sh.conns[idx]
	rx_feed(c, data)
	if c.ev_messages > 0 {
		sync.atomic_add(&sh.stat_messages, i64(c.ev_messages))
		sync.atomic_add(&sh.stat_payload, i64(c.ev_bytes))
	}
	if c.ev_missed > 0 {
		sync.atomic_add(&sh.stat_missed, i64(c.ev_missed))
	}
	if c.ev_bad > 0 {
		sync.atomic_add(&sh.stat_bad, i64(c.ev_bad))
	}
	if c.ev_closed > 0 {
		sync.atomic_add(&sh.stat_closed, i64(c.ev_closed))
	}
	if c.ping_pending {
		if !raw_pong_send(c.sock, c.ping_buf[:c.ping_acc]) {
			sh.send_failed = true
		}
		c.ping_pending = false
	}
	if sh.measuring && sh.threshold > 0 && !sh.window_done[idx] && c.messages - sh.base_messages[idx] >= sh.threshold {
		sh.window_done[idx] = true
		sh.incomplete -= 1
	}
}

// shard_space_path writes prefix followed by the decimal value of n into buf.
shard_space_path :: proc(buf: []u8, prefix: string, n: int) -> string {
	pos := copy(buf, transmute([]u8)prefix)
	start := pos
	m := n
	if m == 0 {
		buf[pos] = '0'
		pos += 1
	}
	for m > 0 {
		buf[pos] = u8('0' + m % 10)
		pos += 1
		m /= 10
	}
	for i in 0 ..< (pos - start) / 2 {
		buf[start + i], buf[pos - 1 - i] = buf[pos - 1 - i], buf[start + i]
	}
	return string(buf[:pos])
}

// raw_shard_poll_once waits up to timeout_ms for socket data and reads what arrived.
// It also answers a message-count copy request of the main thread.
raw_shard_poll_once :: proc(sh: ^Raw_Shard, timeout_ms: int) {
	if sync.atomic_load(&sh.copy_req) != 0 {
		for i in 0 ..< len(sh.conns) { sh.copy_dest[sh.first_global + i * sh.stride] = sh.conns[i].messages }
		sync.atomic_store(&sh.copy_req, 0)
		sync.sema_post(&sh.copy_done)
	}
	if len(sh.conns) == 0 {
		time.sleep(time.Millisecond)
		return
	}
	count, perr := linux.poll(sh.pollfds[:len(sh.conns)], i32(timeout_ms))
	if perr == .EINTR {
		return
	}
	if perr != .NONE {
		time.sleep(time.Millisecond)
		return
	}
	if count <= 0 {
		return
	}
	for i in 0 ..< len(sh.conns) {
		revents := sh.pollfds[i].revents
		if !(.IN in revents) && !(.ERR in revents) && !(.HUP in revents) {
			continue
		}
		if sh.conns[i].eof {
			continue
		}
		n, err := net.recv_tcp(sh.conns[i].sock, sh.buf[:])
		if err != nil || n <= 0 {
			sh.conns[i].eof = true
			sh.pollfds[i].fd = -1
			sync.atomic_add(&sh.stat_eof, 1)
			continue
		}
		raw_shard_feed(sh, i, sh.buf[:n])
	}
}

// raw_shard_open_all opens count sockets one after another and feeds each handshake tail.
raw_shard_open_all :: proc(sh: ^Raw_Shard) {
	deadline := time.tick_add(time.tick_now(), 30 * time.Second)
	for opened_want := 0; opened_want < sh.count; opened_want += 1 {
		if time.tick_since(deadline) > 0 {
			sh.open_failed = true
			break
		}
		path := sh.path
		path_buf: [64]u8
		if sh.path_stride > 0 {
			path = shard_space_path(path_buf[:], sh.path_prefix, (sh.first_global + opened_want * sh.stride) / sh.path_stride)
		}
		hs := raw_handshake(sh.port, path)
		if !hs.ok {
			sh.open_failed = true
			continue
		}
		idx := len(sh.conns)
		_, aerr := append(&sh.conns, Rx_Conn{sock = hs.sock})
		if aerr != nil {
			net.close(hs.sock)
			sh.open_failed = true
			continue
		}
		sh.pollfds[idx].fd = socket_fd(hs.sock)
		sh.pollfds[idx].events = {.IN}
		sh.opened += 1
		if hs.used > hs.body_off {
			raw_shard_feed(sh, idx, hs.buf[hs.body_off:hs.used])
		}
	}
}

// raw_shard_measure runs one counted round: per-connection baselines, due sends, and the exit test.
raw_shard_measure :: proc(sh: ^Raw_Shard, epoch: i64) {
	for i in 0 ..< len(sh.conns) {
		sh.base_messages[i] = sh.conns[i].messages
		sh.window_done[i] = false
		sh.conns[i].expected = sh.expect_exact
		sh.conns[i].expect_sub = sh.expect_sub
		sh.conns[i].seen_at = false
		sh.conns[i].max_gap = 0
	}
	sh.incomplete = len(sh.conns)
	sh.timed_out = false
	sh.send_failed = false
	sh.measuring = true
	// A message that arrived before the baseline would be missing in the round, so nobody sends yet.
	sync.sema_post(&sh.armed_sema)
	for sync.atomic_load(&sh.send_epoch) != epoch && sync.atomic_load(&sh.stop_flag) == 0 {
		time.sleep(20 * time.Microsecond)
	}
	cpu0 := thread_cpu_seconds()
	start := time.tick_now()
	deadline := time.tick_add(start, 25 * time.Second)
	rounds_sent := 0
	for {
		duration_done := sh.measure_ms > 0 && time.tick_since(start) >= time.Duration(sh.measure_ms) * time.Millisecond
		if (sh.incomplete <= 0 || duration_done) && (sh.send_frame == nil || rounds_sent >= sh.send_rounds) {
			break
		}
		if sync.atomic_load(&sh.stop_flag) != 0 || time.tick_since(deadline) > 0 {
			sh.timed_out = true
			break
		}
		if sh.send_frame != nil {
			for rounds_sent < sh.send_rounds && time.tick_since(time.tick_add(start, sh.send_interval * time.Duration(rounds_sent))) >= 0 {
				burst := sh.send_burst
				if burst < 1 {
					burst = 1
				}
				for idx in sh.send_locals {
					for _ in 0 ..< burst {
						if !raw_send_all(sh.conns[idx].sock, sh.send_frame) {
							sh.send_failed = true
						}
					}
				}
				rounds_sent += 1
			}
		}
		raw_shard_poll_once(sh, 2)
	}
	sh.measuring = false
	sh.client_cpu = thread_cpu_seconds() - cpu0
	sh.max_gap = 0
	for i in 0 ..< len(sh.conns) { if sh.conns[i].max_gap > sh.max_gap { sh.max_gap = sh.conns[i].max_gap } }
}

// raw_shard_run is the thread entry: open, drain rounds, then close sockets after quit.
raw_shard_run :: proc(data: rawptr) {
	sh := cast(^Raw_Shard)data
	raw_shard_open_all(sh)
	sync.sema_post(&sh.ready_sema)
	last_epoch: i64 = 0
	for sync.atomic_load(&sh.stop_flag) == 0 {
		epoch := sync.atomic_load(&sh.go_epoch)
		if epoch != last_epoch {
			last_epoch = epoch
			raw_shard_measure(sh, epoch)
			sync.sema_post(&sh.done_sema)
			continue
		}
		raw_shard_poll_once(sh, 2)
	}
	sync.sema_post(&sh.done_sema)
	sync.sema_wait(&sh.quit_sema)
	for i in 0 ..< len(sh.conns) {
		net.close(sh.conns[i].sock)
	}
}

// raw_clients_start makes the shards of cfg and starts their threads.
// Memory: raw_clients_stop frees the set. Failure: ok is false and no set is returned.
raw_clients_start :: proc(cfg: Raw_Client_Cfg) -> (set: ^Raw_Client_Set, ok: bool) {
	if cfg.total <= 0 || cfg.port <= 0 {
		return nil, false
	}
	shard_count := cfg.shards
	if shard_count < 1 {
		shard_count = 1
	}
	if shard_count > cfg.total {
		shard_count = cfg.total
	}
	st, serr := new(Raw_Client_Set, context.allocator)
	if serr != nil || st == nil {
		return nil, false
	}
	st.shards, serr = make([]Raw_Shard, shard_count, context.allocator)
	if serr != nil {
		free(st, context.allocator)
		return nil, false
	}
	st.threads = make([]^thread.Thread, shard_count)
	counts := make([]int, shard_count)
	sends := make([][dynamic]int, shard_count)
	for i in 0 ..< shard_count {
		sends[i] = make([dynamic]int, 0, 8)
	}
	send_bad := false
	for g in 0 ..< cfg.total {
		s := g % shard_count
		if g < cfg.send_every {
			_, aerr := append(&sends[s], counts[s])
			if aerr != nil {
				send_bad = true
			}
		}
		counts[s] += 1
	}
	if send_bad {
		for i in 0 ..< shard_count {
			delete(sends[i])
		}
		delete(sends)
		delete(counts)
		delete(st.shards)
		delete(st.threads)
		free(st, context.allocator)
		return nil, false
	}
	for s in 0 ..< shard_count {
		sh := &st.shards[s]
		sh.port = cfg.port
		sh.path = cfg.path
		sh.path_prefix = cfg.path_prefix
		sh.path_stride = cfg.path_stride
		sh.first_global = s
		sh.stride = shard_count
		sh.count = counts[s]
		sh.expect_exact = cfg.expect_exact
		sh.expect_sub = cfg.expect_sub
		sh.send_frame = cfg.send_frame
		sh.send_locals = sends[s][:]
		sh.send_rounds = cfg.send_rounds
		sh.send_interval = cfg.send_interval
		sh.send_burst = cfg.send_burst
		sh.threshold = cfg.threshold
		sh.conns = make([dynamic]Rx_Conn, 0, counts[s])
		sh.pollfds = make([]linux.Poll_Fd, counts[s])
		sh.base_messages = make([]int, counts[s])
		sh.window_done = make([]bool, counts[s])
		for i in 0 ..< counts[s] {
			sh.pollfds[i].fd = -1
			sh.pollfds[i].events = {.IN}
		}
	}
	delete(counts)
	delete(sends)
	for s in 0 ..< shard_count {
		t := thread.create_and_start_with_data(rawptr(&st.shards[s]), raw_shard_run)
		if t == nil {
			raw_clients_stop(st)
			return nil, false
		}
		st.threads[s] = t
	}
	return st, true
}

// raw_clients_destroy frees a stopped client set in the allocator that made it.
raw_clients_destroy :: proc(set: ^Raw_Client_Set) {
	if set == nil {
		return
	}
	for s in 0 ..< len(set.shards) {
		sh := &set.shards[s]
		delete(sh.conns)
		delete(sh.pollfds)
		delete(sh.base_messages)
		delete(sh.window_done)
		if sh.send_locals != nil {
			delete(sh.send_locals)
		}
	}
	delete(set.shards)
	delete(set.threads)
	free(set, context.allocator)
}

// raw_clients_stop asks every shard to end, posts quit, joins the threads, and frees the set.
raw_clients_stop :: proc(set: ^Raw_Client_Set) {
	if set == nil {
		return
	}
	for s in 0 ..< len(set.shards) {
		sync.atomic_store(&set.shards[s].stop_flag, 1)
	}
	for s in 0 ..< len(set.shards) {
		sync.sema_post(&set.shards[s].quit_sema)
	}
	for s in 0 ..< len(set.shards) {
		if set.threads[s] != nil {
			thread.join(set.threads[s])
			thread.destroy(set.threads[s])
			set.threads[s] = nil
		}
	}
	raw_clients_destroy(set)
}

// raw_clients_wait_ready waits for every shard to finish opening and tells whether all did.
raw_clients_wait_ready :: proc(set: ^Raw_Client_Set) -> bool {
	for s in 0 ..< len(set.shards) { if !sync.sema_wait_with_timeout(&set.shards[s].ready_sema, 30 * time.Second) { return false } }
	return true
}

// raw_clients_snapshot sums the atomic counters of all shards.
raw_clients_snapshot :: proc(set: ^Raw_Client_Set) -> Raw_Totals {
	out: Raw_Totals
	for s in 0 ..< len(set.shards) {
		sh := &set.shards[s]
		out.opened += sh.opened
		out.messages += sync.atomic_load(&sh.stat_messages)
		out.payload_bytes += sync.atomic_load(&sh.stat_payload)
		out.missed += sync.atomic_load(&sh.stat_missed)
		out.bad += sync.atomic_load(&sh.stat_bad)
		out.closed += sync.atomic_load(&sh.stat_closed) + sync.atomic_load(&sh.stat_eof)
	}
	return out
}

// raw_clients_settle waits until the counters stop moving, at most max_wait.
raw_clients_settle :: proc(set: ^Raw_Client_Set, max_wait: time.Duration) -> bool {
	prev := raw_clients_snapshot(set)
	start := time.tick_now()
	for time.tick_since(start) < max_wait {
		time.sleep(60 * time.Millisecond)
		cur := raw_clients_snapshot(set)
		if raw_totals_same(prev, cur) {
			return true
		}
		prev = cur
	}
	return false
}

// raw_clients_set_expect sets the per-message checks of the next round on every shard.
raw_clients_set_expect :: proc(set: ^Raw_Client_Set, exact: []u8, sub: string) {
	for s in 0 ..< len(set.shards) {
		set.shards[s].expect_exact = exact
		set.shards[s].expect_sub = sub
	}
}

// raw_clients_go starts the next counted round and returns once every shard has its baselines.
// A shard that never answers shows up as a failed raw_clients_wait_done.
raw_clients_go :: proc(set: ^Raw_Client_Set) {
	for s in 0 ..< len(set.shards) {
		sync.atomic_add(&set.shards[s].go_epoch, 1)
	}
	for s in 0 ..< len(set.shards) { _ = sync.sema_wait_with_timeout(&set.shards[s].armed_sema, 5 * time.Second) }
	for s in 0 ..< len(set.shards) {
		sync.atomic_store(&set.shards[s].send_epoch, sync.atomic_load(&set.shards[s].go_epoch))
	}
}

// raw_clients_wait_done waits for every shard to finish the round.
raw_clients_wait_done :: proc(set: ^Raw_Client_Set) -> bool {
	for s in 0 ..< len(set.shards) { if !sync.sema_wait_with_timeout(&set.shards[s].done_sema, 30 * time.Second) { return false } }
	return true
}

// raw_clients_round_bad tells whether any shard timed out or failed a send in its last round.
raw_clients_round_bad :: proc(set: ^Raw_Client_Set) -> bool {
	for s in 0 ..< len(set.shards) {
		if set.shards[s].timed_out || set.shards[s].send_failed {
			return true
		}
	}
	return false
}

// raw_clients_timeout_count counts shards that timed out in their last round.
raw_clients_timeout_count :: proc(set: ^Raw_Client_Set) -> int {
	n := 0
	for s in 0 ..< len(set.shards) {
		if set.shards[s].timed_out {
			n += 1
		}
	}
	return n
}

// raw_clients_client_cpu sums the round CPU times of all shard threads.
raw_clients_client_cpu :: proc(set: ^Raw_Client_Set) -> f64 {
	total := 0.0
	for s in 0 ..< len(set.shards) {
		total += set.shards[s].client_cpu
	}
	return total
}

// raw_clients_set_round sets the threshold, sends, and duration of the next round on every shard.
// Call it before raw_clients_go; the epoch store orders the plain writes.
raw_clients_set_round :: proc(set: ^Raw_Client_Set, threshold: int, send_frame: []u8, send_rounds: int, send_interval: time.Duration, measure_ms: int, send_burst: int) {
	for s in 0 ..< len(set.shards) {
		sh := &set.shards[s]
		sh.threshold = threshold
		sh.send_frame = send_frame
		sh.send_rounds = send_rounds
		sh.send_interval = send_interval
		sh.send_burst = send_burst
		sh.measure_ms = measure_ms
	}
}

// raw_clients_copy_messages copies the per-connection message totals into dest, by global index.
// Memory: dest belongs to the caller and must hold one entry per connection. Failure: false on a timeout.
raw_clients_copy_messages :: proc(set: ^Raw_Client_Set, dest: []int) -> bool {
	for s in 0 ..< len(set.shards) {
		set.shards[s].copy_dest = dest
		sync.atomic_store(&set.shards[s].copy_req, 1)
	}
	for s in 0 ..< len(set.shards) { if !sync.sema_wait_with_timeout(&set.shards[s].copy_done, 30 * time.Second) { return false } }
	return true
}

// raw_clients_max_gap returns the largest gap between two messages of one connection in the last round.
raw_clients_max_gap :: proc(set: ^Raw_Client_Set) -> time.Duration {
	best: time.Duration = 0
	for s in 0 ..< len(set.shards) {
		if set.shards[s].max_gap > best {
			best = set.shards[s].max_gap
		}
	}
	return best
}
