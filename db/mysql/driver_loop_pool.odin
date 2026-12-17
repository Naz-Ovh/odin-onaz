// Per-loop lock-free async pool binding Pool policy to Async_Conn slots.
package mysql

import "core:mem"
import "core:net"
import nloop "onaz:net/loop"

// Core_Config is the startup configuration consumed by Core.
Core_Config :: Client_Config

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
	startup:     Core_Config,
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
	token:  Pool_Waiter_Handle,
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
	slot_conn_ids:   [POOL_MAX_SLOTS]u64,
	resetting:       [POOL_MAX_SLOTS]bool,
	reset_failed:    [POOL_MAX_SLOTS]bool,
	conn_failed:     [POOL_MAX_SLOTS]bool,
	conn_error:      [POOL_MAX_SLOTS]Error,
	reap:            [POOL_MAX_SLOTS]bool,
	waiters:         [POOL_MAX_SLOTS]Async_Pool_Waiter_Link,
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
	a := allocator
	if a.procedure == nil {
		a = context.allocator
	}
	p^ = {}
	if err := pool_init(&p.pool, cfg.pool); err != .None {
		return err
	}
	if len(cfg.unix_path) == 0 && (cfg.endpoint.port <= 0 || cfg.endpoint.port > 65535) {
		p^ = {}
		return .Invalid_Argument
	}
	total := p.pool.cfg.max_size + p.pool.cfg.reserve_pool_size
	if total <= 0 || total > POOL_MAX_SLOTS {
		p^ = {}
		return .Invalid_Argument
	}
	conns, cerr := make([]Async_Conn, total, a)
	if cerr != nil {
		p^ = {}
		return .Out_Of_Memory
	}
	links, lerr := make([]Async_Pool_Link, total, a)
	if lerr != nil {
		delete(conns, a)
		p^ = {}
		return .Out_Of_Memory
	}
	pending, perr := make([]Async_Pool_Pending, total, a)
	if perr != nil {
		delete(links, a)
		delete(conns, a)
		p^ = {}
		return .Out_Of_Memory
	}
	p.loop = l
	p.config = cfg
	p.allocator = a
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
	res, err := pool_checkout(&p.pool, now_ms)
	if err != .None {
		return err
	}
	switch res.action {
	case .Connect:
		return _async_pool_start_connect(p, res.handle, cb)
	case .Wait:
		idx := _async_pool_waiter_idx(res.waiter)
		if idx < 0 || idx >= len(p.waiters) {
			return .Pool_Full
		}
		p.waiters[idx] = Async_Pool_Waiter_Link{active = true, token = res.waiter, cb = cb}
		return .None
	case .Use, .Reset, .Check:
		if derr := _async_pool_deliver_acquired(p, res.handle, cb); derr != .None {
			return derr
		}
		return .None
	}
	return .None
}

// async_pool_release sends COM_RESET_CONNECTION, then returns the slot to the pool.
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
	slot, ok := pool_validate(&p.pool, handle)
	if !ok || slot.state != .Checked_Out {
		return .Pool_Invalid_Handle
	}
	if p.resetting[idx] {
		return .Invalid_State
	}
	c := &p.conns[idx]
	p.slot_handles[idx] = handle
	p.resetting[idx] = true
	p.reset_failed[idx] = false
	if err := async_conn_reset_connection(c); err != .None {
		p.resetting[idx] = false
		_ = pool_discard(&p.pool, handle)
		_async_pool_clear_slot(p, idx)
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
	_async_pool_housekeep(p, now_ms)
	if !p.initialized || p.destroying {
		return .Invalid_State
	}
	closed, rerr := pool_reap(&p.pool, now_ms)
	if rerr != .None {
		return rerr
	}
	for _ in 0 ..< closed {
		cid, ok := pool_take_closed(&p.pool)
		if !ok {
			break
		}
		for i in 0 ..< len(p.conns) {
			if p.slot_conn_ids[i] != cid {
				continue
			}
			async_conn_destroy(&p.conns[i])
			_async_pool_clear_slot(p, i)
			break
		}
	}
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
	return int(h.index)
}

@(private)
_async_pool_waiter_idx :: proc(w: Pool_Waiter_Handle) -> int {
	return int(w.index)
}

@(private)
_async_pool_clear_slot :: proc(p: ^Async_Pool, idx: int) {
	if idx < 0 || idx >= POOL_MAX_SLOTS {
		return
	}
	p.slot_handles[idx] = {}
	p.slot_conn_ids[idx] = 0
	p.resetting[idx] = false
	p.reset_failed[idx] = false
	p.pending[idx] = {}
}

@(private)
_async_pool_housekeep :: proc(p: ^Async_Pool, now_ms: i64) {
	if p == nil || !p.initialized || p.destroying {
		return
	}
	for i in 0 ..< len(p.conns) {
		if p.reap[i] {
			if p.conns[i].state != .Uninitialized {
				async_conn_destroy(&p.conns[i])
			}
			p.reap[i] = false
			_async_pool_clear_slot(p, i)
		}
	}
	if p.need_service {
		p.need_service = false
		_async_pool_service_waiters(p, now_ms)
	}
}

@(private)
_async_pool_deliver_acquired :: proc(p: ^Async_Pool, handle: Pool_Handle, cb: Async_Pool_Callback) -> Error {
	idx := _async_pool_idx(handle)
	if idx < 0 || idx >= len(p.conns) {
		_ = pool_discard(&p.pool, handle)
		return .Pool_Invalid_Handle
	}
	c := &p.conns[idx]
	if c.state != .Ready {
		_ = pool_discard(&p.pool, handle)
		_async_pool_clear_slot(p, idx)
		p.reap[idx] = true
		p.need_service = true
		async_conn_close(c)
		return .Invalid_State
	}
	_ = pool_reset_done(&p.pool, handle)
	p.slot_handles[idx] = handle
	if cid, ok := pool_conn_id(&p.pool, handle); ok {
		p.slot_conn_ids[idx] = cid
	}
	if cb.on_acquired != nil {
		cb.on_acquired(p, handle, c, cb.user_data)
	}
	return .None
}

@(private)
_async_pool_start_connect :: proc(p: ^Async_Pool, handle: Pool_Handle, cb: Async_Pool_Callback) -> Error {
	idx := _async_pool_idx(handle)
	if idx < 0 || idx >= len(p.conns) {
		_ = pool_discard(&p.pool, handle)
		return .Pool_Full
	}
	if p.reap[idx] {
		if p.conns[idx].state != .Uninitialized {
			async_conn_destroy(&p.conns[idx])
		}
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
	err := async_conn_init(c, p.loop, p.config.startup, cbs, p.allocator)
	if err == .None {
		if len(p.config.unix_path) > 0 {
			err = async_conn_connect_unix(c, p.config.unix_path)
		} else {
			err = async_conn_connect_tcp(c, p.config.endpoint)
		}
	}
	if err != .None {
		async_conn_destroy(c)
		_ = pool_discard(&p.pool, handle)
		_async_pool_clear_slot(p, idx)
		return err
	}
	p.slot_handles[idx] = handle
	p.slot_conn_ids[idx] = 0
	if cid, ok := pool_conn_id(&p.pool, handle); ok {
		p.slot_conn_ids[idx] = cid
	}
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
	pend := p.pending[idx]
	if !pend.active {
		return
	}
	p.pending[idx] = {}
	if err := _async_pool_deliver_acquired(p, pend.handle, pend.cb); err != .None {
		if pend.cb.on_error != nil {
			pend.cb.on_error(p, err, pend.cb.user_data)
		}
	}
}

@(private)
_async_pool_conn_event :: proc(c: ^Async_Conn, ev: Event, ud: rawptr) {
	p, idx, ok := _async_pool_link_slot(ud)
	if !ok {
		return
	}
	if p.resetting[idx] {
		if ev.kind == .ERR {
			p.reset_failed[idx] = true
		}
		if ev.kind == .OK || ev.kind == .ERR {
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
		p.pending[idx] = {}
		_ = pool_discard(&p.pool, pend.handle)
		_async_pool_clear_slot(p, idx)
		p.reap[idx] = true
		p.need_service = true
		if pend.cb.on_error != nil {
			pend.cb.on_error(p, err if failed else .IO_Error, pend.cb.user_data)
		}
		return
	}
	handle := p.slot_handles[idx]
	if handle != {} {
		_ = pool_discard(&p.pool, handle)
	}
	_async_pool_clear_slot(p, idx)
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
	if failed || handle == {} {
		if handle != {} {
			_ = pool_discard(&p.pool, handle)
		}
		_async_pool_clear_slot(p, idx)
		p.reap[idx] = true
		p.need_service = true
		async_conn_close(&p.conns[idx])
		return
	}
	_ = pool_reset_done(&p.pool, handle)
	if rerr := pool_return(&p.pool, handle, p.now_ms); rerr != .None {
		_ = pool_discard(&p.pool, handle)
		_async_pool_clear_slot(p, idx)
		p.reap[idx] = true
		p.need_service = true
		async_conn_close(&p.conns[idx])
		return
	}
	_async_pool_service_waiters(p, p.now_ms)
}

@(private)
_async_pool_poll_waiter :: proc(p: ^Async_Pool, idx: int, now_ms: i64) -> bool {
	link := p.waiters[idx]
	token := link.token
	res, err := pool_waiter_poll(&p.pool, token, now_ms)
	if err == .Pool_Wait_Timeout || err == .Pool_Invalid_Handle || err != .None {
		p.waiters[idx] = {}
		if link.cb.on_error != nil {
			link.cb.on_error(p, err, link.cb.user_data)
		}
		return true
	}
	if res.action == .Wait {
		return false
	}
	p.waiters[idx] = {}
	switch res.action {
	case .Use, .Reset, .Check:
		if derr := _async_pool_deliver_acquired(p, res.handle, link.cb); derr != .None {
			if link.cb.on_error != nil {
				link.cb.on_error(p, derr, link.cb.user_data)
			}
		}
	case .Connect:
		if cerr := _async_pool_start_connect(p, res.handle, link.cb); cerr != .None {
			if link.cb.on_error != nil {
				link.cb.on_error(p, cerr, link.cb.user_data)
			}
		}
	case .Wait:
	}
	return true
}

@(private)
_async_pool_service_waiters :: proc(p: ^Async_Pool, now_ms: i64) {
	if p == nil || !p.initialized || p.destroying || p.servicing {
		return
	}
	p.servicing = true
	defer p.servicing = false
	for i in 0 ..< POOL_MAX_SLOTS {
		if !p.initialized || p.destroying {
			return
		}
		if !p.waiters[i].active {
			continue
		}
		_ = _async_pool_poll_waiter(p, i, now_ms)
	}
}

@(private)
_async_pool_timeout_waiters :: proc(p: ^Async_Pool, now_ms: i64) {
	for i in 0 ..< POOL_MAX_SLOTS {
		if !p.waiters[i].active {
			continue
		}
		_ = _async_pool_poll_waiter(p, i, now_ms)
	}
}
