// Per-loop lock-free async pool binding Pool policy to Async_Conn slots.
package postgres

import "core:mem"
import "core:net"
import nloop "onaz:net/loop"
import tls "onaz:crypto/tls"

// Async_Pool_Acquire_Proc receives a checked-out connection; the caller releases it later.
Async_Pool_Acquire_Proc :: proc(p: ^Async_Pool, handle: Pool_Handle, conn: ^Async_Conn, user_data: rawptr)

// Async_Pool_Error_Proc reports a failed checkout, connect or wait timeout.
Async_Pool_Error_Proc :: proc(p: ^Async_Pool, err: Error, user_data: rawptr)

// Async_Pool_Callback carries one checkout completion handler.
Async_Pool_Callback :: struct {
	on_acquired: Async_Pool_Acquire_Proc,
	on_error:    Async_Pool_Error_Proc,
	user_data:   rawptr,
}

// Async_Pool_Config configures pool policy, connection target and optional TLS.
Async_Pool_Config :: struct {
	pool:        Pool_Config,
	startup:      Core_Config,
	tls_cfg:      Maybe(tls.Client_Config),
	quantum_safe: bool,
	endpoint:    net.Endpoint,
	unix_path:   string,
	on_event:    proc(p: ^Async_Pool, handle: Pool_Handle, conn: ^Async_Conn, ev: Event, user_data: rawptr),
	on_error:    proc(p: ^Async_Pool, handle: Pool_Handle, conn: ^Async_Conn, err: Error, user_data: rawptr),
	on_close:    proc(p: ^Async_Pool, handle: Pool_Handle, user_data: rawptr),
	user_data:   rawptr,
}

@(private)
Async_Pool_Link :: struct {
	pool:  ^Async_Pool,
	index: int,
}

@(private)
Async_Pool_Pending :: struct {
	active: bool,
	handle: Pool_Handle,
	cb:     Async_Pool_Callback,
}

@(private)
Async_Pool_Waiter_Link :: struct {
	active: bool,
	token:  Pool_Waiter,
	cb:     Async_Pool_Callback,
}

// Async_Pool is a fixed-slot per-loop pool; zero value plus async_pool_init is valid.
Async_Pool :: struct {
	pool:            Pool,
	loop:            ^nloop.Loop,
	config:          Async_Pool_Config,
	allocator:       mem.Allocator,
	conns:           []Async_Conn,
	links:           []Async_Pool_Link,
	pending:         []Async_Pool_Pending,
	slot_handles:    [POOL_MAX_SLOTS]Pool_Handle,
	resetting:       [POOL_MAX_SLOTS]bool,
	reset_failed:    [POOL_MAX_SLOTS]bool,
	conn_failed:     [POOL_MAX_SLOTS]bool,
	conn_error:      [POOL_MAX_SLOTS]Error,
	reap:            [POOL_MAX_SLOTS]bool,
	waiters:         [POOL_MAX_WAITERS]Async_Pool_Waiter_Link,
	now_ms:          i64,
	initialized:     bool,
	destroying:      bool,
	need_service:    bool,
	servicing:       bool,
}

// async_pool_init validates configuration and reserves connection slots.
@(require_results)
async_pool_init :: proc(
	p: ^Async_Pool,
	l: ^nloop.Loop,
	cfg: Async_Pool_Config,
	allocator := context.allocator,
) -> Error {
	if p == nil || l == nil || p.initialized || p.conns != nil {
		return .Invalid_Argument
	}
	p^ = {}
	if err := pool_init(&p.pool, cfg.pool); err != .None {
		return err
	}
	if len(cfg.unix_path) == 0 && (cfg.endpoint.port <= 0 || cfg.endpoint.port > 65535) {
		_ = pool_destroy(&p.pool)
		return .Invalid_Argument
	}
	total := cfg.pool.max_size + cfg.pool.reserve_size
	if total <= 0 || total > POOL_MAX_SLOTS {
		_ = pool_destroy(&p.pool)
		return .Invalid_Argument
	}
	conns, cerr := make([]Async_Conn, total, allocator)
	if cerr != nil {
		_ = pool_destroy(&p.pool)
		return .Out_Of_Memory
	}
	links, lerr := make([]Async_Pool_Link, total, allocator)
	if lerr != nil {
		delete(conns, allocator)
		_ = pool_destroy(&p.pool)
		return .Out_Of_Memory
	}
	pending, perr := make([]Async_Pool_Pending, total, allocator)
	if perr != nil {
		delete(links, allocator)
		delete(conns, allocator)
		_ = pool_destroy(&p.pool)
		return .Out_Of_Memory
	}
	p.loop = l
	p.config = cfg
	p.allocator = allocator
	p.conns = conns
	p.links = links
	p.pending = pending
	for i in 0 ..< total {
		p.links[i] = Async_Pool_Link{pool = p, index = i}
	}
	p.initialized = true
	return .None
}

// async_pool_acquire checks out an idle connection, starts a connect, or queues a waiter.
@(require_results)
async_pool_acquire :: proc(p: ^Async_Pool, now_ms: i64, cb: Async_Pool_Callback) -> Error {
	if p == nil || !p.initialized || p.destroying || cb.on_acquired == nil {
		return .Invalid_Argument
	}
	p.now_ms = now_ms
	_async_pool_housekeep(p, now_ms)
	if !p.initialized || p.destroying {
		return .Invalid_State
	}
	res, err := pool_acquire(&p.pool, now_ms)
	if err != .None {
		return err
	}
	switch res.action {
	case .Acquired:
		conn := cast(^Async_Conn)res.connection
		if conn == nil {
			_, _ = pool_discard(&p.pool, res.handle)
			return .Invalid_State
		}
		cb.on_acquired(p, res.handle, conn, cb.user_data)
		return .None
	case .Connect:
		return _async_pool_start_connect(p, res.handle, cb)
	case .Wait:
		idx := _async_pool_waiter_idx(res.waiter)
		if idx < 0 || idx >= len(p.waiters) {
			return .Pool_Full
		}
		p.waiters[idx] = Async_Pool_Waiter_Link{
			active = true,
			token = res.waiter,
			cb = cb,
		}
		return .None
	}
	return .None
}

// async_pool_release sends DISCARD ALL asynchronously, then returns the slot to the pool.
@(require_results)
async_pool_release :: proc(p: ^Async_Pool, handle: Pool_Handle, now_ms: i64) -> Error {
	if p == nil || !p.initialized || p.destroying {
		return .Invalid_Argument
	}
	p.now_ms = now_ms
	_async_pool_housekeep(p, now_ms)
	if !p.initialized || p.destroying {
		return .Invalid_State
	}
	idx := _async_pool_idx(handle)
	if idx < 0 || idx >= len(p.conns) {
		return .Pool_Invalid_Handle
	}
	_, _, ok := _pool_lookup(&p.pool, handle, .Checked_Out)
	if !ok {
		return .Pool_Invalid_Handle
	}
	if p.resetting[idx] {
		return .Invalid_State
	}
	c := &p.conns[idx]
	p.slot_handles[idx] = handle
	p.resetting[idx] = true
	p.reset_failed[idx] = false
	if err := async_conn_query(c, "DISCARD ALL"); err != .None {
		p.resetting[idx] = false
		_, _ = pool_discard(&p.pool, handle)
		p.slot_handles[idx] = 0
		p.reap[idx] = true
		async_conn_close(c)
		p.need_service = true
		return err
	}
	return .None
}

// async_pool_sweep expires idle connections and waiters using caller-supplied time.
@(require_results)
async_pool_sweep :: proc(p: ^Async_Pool, now_ms: i64) -> Error {
	if p == nil || !p.initialized || p.destroying {
		return .Invalid_Argument
	}
	p.now_ms = now_ms
	evicted := pool_sweep(&p.pool, now_ms)
	for e in evicted {
		idx := _async_pool_idx(e.handle)
		if idx < 0 || idx >= len(p.conns) {
			continue
		}
		if e.connection != nil {
			async_conn_destroy(&p.conns[idx])
		} else {
			async_conn_destroy(&p.conns[idx])
		}
		p.slot_handles[idx] = 0
		p.resetting[idx] = false
		p.reset_failed[idx] = false
		p.reap[idx] = false
	}
	_async_pool_housekeep(p, now_ms)
	_async_pool_timeout_waiters(p, now_ms)
	_async_pool_service_waiters(p, now_ms)
	return .None
}

// async_pool_destroy closes every connection and releases pool memory.
async_pool_destroy :: proc(p: ^Async_Pool) {
	if p == nil || !p.initialized || p.destroying {
		return
	}
	p.destroying = true
	for i in 0 ..< len(p.conns) {
		async_conn_destroy(&p.conns[i])
	}
	_ = pool_destroy(&p.pool)
	if p.conns != nil {
		delete(p.conns, p.allocator)
	}
	if p.links != nil {
		delete(p.links, p.allocator)
	}
	if p.pending != nil {
		delete(p.pending, p.allocator)
	}
	p^ = {}
}

// --- internal lifecycle ---

@(private)
_async_pool_idx :: proc(h: Pool_Handle) -> int {
	return int(u32(u64(h)))
}

@(private)
_async_pool_waiter_idx :: proc(w: Pool_Waiter) -> int {
	return int(u32(u64(w)))
}

@(private)
_async_pool_housekeep :: proc(p: ^Async_Pool, now_ms: i64) {
	if p == nil || !p.initialized || p.destroying {
		return
	}
	for i in 0 ..< len(p.conns) {
		if p.reap[i] {
			async_conn_destroy(&p.conns[i])
			p.reap[i] = false
		}
	}
	if p.need_service {
		p.need_service = false
		_async_pool_service_waiters(p, now_ms)
	}
}

@(private)
_async_pool_start_connect :: proc(p: ^Async_Pool, handle: Pool_Handle, cb: Async_Pool_Callback) -> Error {
	idx := _async_pool_idx(handle)
	if idx < 0 || idx >= len(p.conns) {
		_, _ = pool_discard(&p.pool, handle)
		return .Pool_Full
	}
	if p.reap[idx] {
		async_conn_destroy(&p.conns[idx])
		p.reap[idx] = false
	}
	c := &p.conns[idx]
	if c.state != .Uninitialized {
		async_conn_destroy(c)
	}
	cbs := Async_Conn_Callbacks{
		on_ready  = _async_pool_conn_ready,
		on_event  = _async_pool_conn_event,
		on_error  = _async_pool_conn_error,
		on_close  = _async_pool_conn_close,
		user_data = &p.links[idx],
	}
	err := async_conn_init(c, p.loop, p.config.startup, p.config.tls_cfg, cbs, p.allocator, p.config.quantum_safe)
	if err == .None {
		if len(p.config.unix_path) > 0 {
			err = async_conn_connect_unix(c, p.config.unix_path)
		} else {
			err = async_conn_connect_tcp(c, p.config.endpoint)
		}
	}
	if err != .None {
		async_conn_destroy(c)
		_, _ = pool_discard(&p.pool, handle)
		p.slot_handles[idx] = 0
		return err
	}
	p.slot_handles[idx] = handle
	p.pending[idx] = Async_Pool_Pending{active = true, handle = handle, cb = cb}
	p.resetting[idx] = false
	p.reset_failed[idx] = false
	p.conn_failed[idx] = false
	p.conn_error[idx] = .None
	return .None
}

@(private)
_async_pool_link_slot :: proc(ud: rawptr) -> (^Async_Pool, int, bool) {
	link := cast(^Async_Pool_Link)ud
	if link == nil || link.pool == nil {
		return nil, -1, false
	}
	p := link.pool
	idx := link.index
	if p.destroying || !p.initialized || idx < 0 || idx >= len(p.conns) {
		return p, idx, false
	}
	return p, idx, true
}

@(private)
_async_pool_conn_ready :: proc(c: ^Async_Conn, ud: rawptr) {
	p, idx, ok := _async_pool_link_slot(ud)
	if !ok {
		return
	}
	pend := &p.pending[idx]
	if !pend.active {
		return
	}
	cb := pend.cb
	handle := pend.handle
	pend.active = false
	if err := pool_attach(&p.pool, handle, c, p.now_ms); err != .None {
		_, _ = pool_discard(&p.pool, handle)
		p.slot_handles[idx] = 0
		p.reap[idx] = true
		p.need_service = true
		if cb.on_error != nil {
			cb.on_error(p, err, cb.user_data)
		}
		return
	}
	if cb.on_acquired != nil {
		cb.on_acquired(p, handle, c, cb.user_data)
	}
}

@(private)
_async_pool_conn_event :: proc(c: ^Async_Conn, ev: Event, ud: rawptr) {
	p, idx, ok := _async_pool_link_slot(ud)
	if !ok {
		return
	}
	if p.resetting[idx] {
		if ev.kind == .Server_Error {
			p.reset_failed[idx] = true
		}
		if ev.kind == .Ready {
			_async_pool_finish_reset(p, idx)
		}
		return
	}
	if p.pending[idx].active {
		return
	}
	if p.config.on_event != nil {
		p.config.on_event(p, p.slot_handles[idx], c, ev, p.config.user_data)
	}
}

@(private)
_async_pool_conn_error :: proc(c: ^Async_Conn, err: Error, ud: rawptr) {
	p, idx, ok := _async_pool_link_slot(ud)
	if !ok {
		return
	}
	p.conn_failed[idx] = true
	p.conn_error[idx] = err
}

@(private)
_async_pool_conn_close :: proc(c: ^Async_Conn, ud: rawptr) {
	link := cast(^Async_Pool_Link)ud
	if link == nil || link.pool == nil {
		return
	}
	p := link.pool
	idx := link.index
	if p.destroying || !p.initialized || idx < 0 || idx >= len(p.conns) {
		return
	}
	if p.reap[idx] {
		return
	}
	failed := p.conn_failed[idx]
	err := p.conn_error[idx]
	p.conn_failed[idx] = false
	p.conn_error[idx] = .None
	pend := p.pending[idx]
	if pend.active {
		p.pending[idx].active = false
		_, _ = pool_discard(&p.pool, pend.handle)
		p.slot_handles[idx] = 0
		p.resetting[idx] = false
		p.reset_failed[idx] = false
		p.reap[idx] = true
		p.need_service = true
		if pend.cb.on_error != nil {
			pend.cb.on_error(p, err if failed else .IO_Error, pend.cb.user_data)
		}
		return
	}
	handle := p.slot_handles[idx]
	if handle != 0 {
		_, _ = pool_discard(&p.pool, handle)
	}
	p.slot_handles[idx] = 0
	p.resetting[idx] = false
	p.reset_failed[idx] = false
	p.reap[idx] = true
	p.need_service = true
	if failed && p.config.on_error != nil {
		p.config.on_error(p, handle, c, err, p.config.user_data)
	}
	if p.config.on_close != nil {
		p.config.on_close(p, handle, p.config.user_data)
	}
}

@(private)
_async_pool_finish_reset :: proc(p: ^Async_Pool, idx: int) {
	if !p.resetting[idx] {
		return
	}
	p.resetting[idx] = false
	handle := p.slot_handles[idx]
	failed := p.reset_failed[idx]
	p.reset_failed[idx] = false
	if failed || handle == 0 {
		if handle != 0 {
			_, _ = pool_discard(&p.pool, handle)
		}
		p.slot_handles[idx] = 0
		p.reap[idx] = true
		p.need_service = true
		async_conn_close(&p.conns[idx])
		return
	}
	evicted, rerr := pool_release(&p.pool, handle, p.now_ms)
	if rerr != .None {
		_, _ = pool_discard(&p.pool, handle)
		p.slot_handles[idx] = 0
		p.reap[idx] = true
		p.need_service = true
		async_conn_close(&p.conns[idx])
		return
	}
	if evicted != nil {
		p.slot_handles[idx] = 0
		p.reap[idx] = true
		p.need_service = true
		async_conn_close(&p.conns[idx])
		return
	}
	_async_pool_service_waiters(p, p.now_ms)
}

@(private)
_async_pool_service_waiters :: proc(p: ^Async_Pool, now_ms: i64) {
	if p == nil || !p.initialized || p.destroying || p.servicing {
		return
	}
	p.servicing = true
	defer p.servicing = false
	for p.pool.waiter_count > 0 {
		if !p.initialized || p.destroying {
			return
		}
		head := p.pool.waiter_head
		if head < 0 || head >= len(p.pool.waiters) || head >= len(p.waiters) {
			break
		}
		wslot := &p.pool.waiters[head]
		token := _pool_waiter_handle(head, wslot.generation)
		link := &p.waiters[head]
		if !link.active || link.token != token {
			break
		}
		res, err := pool_acquire(&p.pool, now_ms, token)
		if err == .Pool_Wait_Timeout {
			cb := link.cb
			link.active = false
			link.token = 0
			if cb.on_error != nil {
				cb.on_error(p, err, cb.user_data)
			}
			continue
		}
		if err != .None {
			cb := link.cb
			link.active = false
			link.token = 0
			if cb.on_error != nil {
				cb.on_error(p, err, cb.user_data)
			}
			continue
		}
		if res.action == .Wait {
			break
		}
		cb := link.cb
		link.active = false
		link.token = 0
		switch res.action {
		case .Acquired:
			conn := cast(^Async_Conn)res.connection
			if conn == nil {
				_, _ = pool_discard(&p.pool, res.handle)
				if cb.on_error != nil {
					cb.on_error(p, .Invalid_State, cb.user_data)
				}
				continue
			}
			if cb.on_acquired != nil {
				cb.on_acquired(p, res.handle, conn, cb.user_data)
			}
		case .Connect:
			if cerr := _async_pool_start_connect(p, res.handle, cb); cerr != .None {
				if cb.on_error != nil {
					cb.on_error(p, cerr, cb.user_data)
				}
			}
		case .Wait:
		}
	}
}

@(private)
_async_pool_timeout_waiters :: proc(p: ^Async_Pool, now_ms: i64) {
	for i in 0 ..< POOL_MAX_WAITERS {
		if !p.pool.waiters[i].active || !p.waiters[i].active {
			continue
		}
		if i == p.pool.waiter_head {
			continue
		}
		token := p.waiters[i].token
		res, err := pool_acquire(&p.pool, now_ms, token)
		if err == .Pool_Wait_Timeout {
			cb := p.waiters[i].cb
			p.waiters[i].active = false
			p.waiters[i].token = 0
			if cb.on_error != nil {
				cb.on_error(p, err, cb.user_data)
			}
		} else if err == .Pool_Invalid_Handle || res.action != .Wait {
			if p.waiters[i].active && p.waiters[i].token == token {
				cb := p.waiters[i].cb
				p.waiters[i].active = false
				p.waiters[i].token = 0
				if err == .Pool_Invalid_Handle && cb.on_error != nil {
					cb.on_error(p, err, cb.user_data)
				}
			}
		}
	}
}
