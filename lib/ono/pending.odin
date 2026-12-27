package ono

import "core:mem"
import "onaz:net/http/parse"

// The starting sizes of a slot fit an ordinary request head and a small upload.
@(private)
SLOT_HEAD_BYTES :: 4096
@(private)
SLOT_HEADERS :: 16
@(private)
SLOT_BODY_BYTES :: 16 * 1024

// SWEEP_MAX_FREE bounds one sweep to a stall of about 2 ms (measured: 2 to 4 ms per 1024 slots).
// A full loop of 4096 slots drains in 8 sweeps.
@(private)
SWEEP_MAX_FREE :: 512

// POOL_LIST_KEEP is the ownership list capacity that is not worth giving back (512 bytes).
@(private)
POOL_LIST_KEEP :: 64

// Internal: one pooled slot for a request head and body that waits for its body or an answer.
Pending_Req :: struct {
	kind:       Req_User_Kind,
	next_free:  ^Pending_Req,
	worker:     rawptr,
	head_bytes: [dynamic]u8,
	headers:    [dynamic]parse.Header,
	body:       [dynamic]u8,
	method:     string,
	path:       string,
	query:      string,
	index:      int, // Position in pending_all, for removal in constant time.
	released:   u64, // Sweep number at the last release.
}

// Matched_Keep holds a head match while the body of an upload-app request arrives.
@(private)
Matched_Keep :: struct {
	matched:     bool,
	route:       rawptr, // The matched route, erased to rawptr while the body waits.
	fallback:    rawptr, // The matched fallback group, erased likewise.
	redirect:    ^Url_Redirect,
	body_plan:   Body_Limit_Plan,
	status:      Router_Status,
	param_count: int,
	method:      string, // The matched method and path, copied into head_bytes.
	path:        string,
	allow:       string,
	params:      [MAX_PARAMS]Param,
}

// Matched_Pending extends a pool slot only when the app has upload routes.
@(private)
Matched_Pending :: struct {
	base:         Pending_Req,
	body_limit:   u64,
	body_message: string,
	keep:         Matched_Keep,
}

// matched_keep recovers the match extension of a slot of an app with uploads.
@(private)
matched_keep :: proc(p: ^Pending_Req) -> ^Matched_Keep {
	mp := cast(^Matched_Pending)p
	return &mp.keep
}

// Limited_Pending extends a pool slot only when the app uses body limits.
@(private)
Limited_Pending :: struct {
	base:         Pending_Req,
	body_limit:   u64,
	body_message: string,
}

// limited_pending recovers the enclosing allocation: base is its first field, and the app owns it
// until the slot is freed. The cast is aligned and both pointers refer to the same live object.
@(private)
limited_pending :: proc(p: ^Pending_Req) -> ^Limited_Pending {
	return (^Limited_Pending)(p)
}

// worker_alloc_pending builds and registers one pool slot, or returns nil and keeps nothing.
@(private, require_results)
worker_alloc_pending :: proc(w: ^Loop_Worker($S)) -> ^Pending_Req {
	p: ^Pending_Req
	if w.app._uploads {
		extra, err := new(Matched_Pending, w.allocator)
		if err != nil {
			return nil
		}
		p = &extra.base
	} else if w.app._body_limits {
		extra, err := new(Limited_Pending, w.allocator)
		if err != nil {
			return nil
		}
		p = &extra.base
	} else {
		var_err: mem.Allocator_Error
		p, var_err = new(Pending_Req, w.allocator)
		if var_err != nil {
			return nil
		}
	}
	head_err, headers_err, body_err: mem.Allocator_Error
	p.head_bytes, head_err = make([dynamic]u8, 0, SLOT_HEAD_BYTES, w.allocator)
	p.headers, headers_err = make([dynamic]parse.Header, 0, SLOT_HEADERS, w.allocator)
	p.body, body_err = make([dynamic]u8, 0, SLOT_BODY_BYTES, w.allocator)
	if head_err == nil && headers_err == nil && body_err == nil {
		p.index = len(w.pending_all)
		if _, aerr := append(&w.pending_all, p); aerr == nil {
			return p
		}
	}
	worker_free_pending(w, p)
	return nil
}

// worker_free_pending releases the memory of one slot, complete or partly built.
@(private)
worker_free_pending :: proc(w: ^Loop_Worker($S), p: ^Pending_Req) {
	delete(p.head_bytes)
	delete(p.headers)
	delete(p.body)
	if w.app._uploads {
		free(cast(^Matched_Pending)p, w.allocator)
	} else if w.app._body_limits {
		free(limited_pending(p), w.allocator)
	} else {
		free(p, w.allocator)
	}
}

// pending_match rebuilds the head match a slot kept while its body arrived.
pending_match :: proc(p: ^Pending_Req, root: ^App($S)) -> Match_Result(S) {
	k := matched_keep(p)
	m := Match_Result(S){
		method = k.method, path = k.path, redirect = k.redirect, allow = k.allow,
		body_plan = k.body_plan, route = cast(^Route_Record(S))k.route,
		fallback = cast(^Fallback_Group(S))k.fallback,
		mres = Router_Result{status = k.status, param_count = k.param_count},
	}
	switch {
	case k.redirect != nil:
	case m.route != nil:
		m.chain = m.route.chain
		m.pattern = &m.route.label
	case m.fallback != nil:
		if k.status == .Method_Not_Allowed {
			m.chain = m.fallback.method_not_allowed_chain
		} else {
			m.chain = m.fallback.not_found_chain
		}
	case k.status == .Method_Not_Allowed:
		m.chain = root.method_not_allowed_chain
	case:
		m.chain = root.not_found_chain
	}
	return m
}

@(private)
worker_pending_acquire :: proc(w: ^Loop_Worker($S)) -> ^Pending_Req {
	p := w.pending_free
	if p != nil {
		w.pending_free = p.next_free
		p.next_free = nil
	} else {
		p = worker_alloc_pending(w)
		if p == nil {
			return nil
		}
	}
	clear(&p.head_bytes)
	clear(&p.headers)
	clear(&p.body)
	p.kind = .Pending
	p.method = ""
	p.path = ""
	p.query = ""
	if w.app._uploads {
		matched_keep(p).matched = false
	}
	p.worker = nil
	return p
}

// worker_pending_release is the one way a slot is given up. The free list is last in, first out,
// so its release stamps never increase from the head.
@(private)
worker_pending_release :: #force_inline proc(w: ^Loop_Worker($S), p: ^Pending_Req) {
	if w == nil || p == nil {
		return
	}
	if cap(p.body) > 64 * 1024 {
		delete(p.body)
		// A failed make is empty but keeps the allocator, so the next checked append allocates.
		p.body, _ = make([dynamic]u8, 0, SLOT_BODY_BYTES, w.allocator)
	}
	p.released = w.sweeps
	p.next_free = w.pending_free
	w.pending_free = p
}

// worker_sweep_pool frees the slots that stayed unused for a whole sweep interval. The most
// recently used one is kept warm, and returns to its starting size if it was unused too.
@(private)
worker_sweep_pool :: proc(w: ^Loop_Worker($S)) {
	head := w.pending_free
	if head == nil {
		return
	}
	last := head
	for last.next_free != nil && last.next_free.released == w.sweeps {
		last = last.next_free
	}
	stale := last.next_free
	for freed := 0; stale != nil && freed < SWEEP_MAX_FREE; freed += 1 {
		next := stale.next_free
		worker_discard_pending(w, stale)
		stale = next
	}
	last.next_free = stale
	if head.released != w.sweeps {
		worker_trim_pending(w, head)
	}
	if cap(w.pending_all) > POOL_LIST_KEEP && len(w.pending_all) < cap(w.pending_all) / 4 {
		// A failed shrink keeps the larger list, which stays valid.
		_, _ = shrink(&w.pending_all, max(2 * len(w.pending_all), POOL_LIST_KEEP))
	}
}

// worker_trim_pending replaces each grown buffer with one of the starting size.
// A failed make is empty but keeps the allocator, so the next checked resize or append allocates.
@(private, cold)
worker_trim_pending :: proc(w: ^Loop_Worker($S), p: ^Pending_Req) {
	if cap(p.head_bytes) > SLOT_HEAD_BYTES {
		delete(p.head_bytes)
		p.head_bytes, _ = make([dynamic]u8, 0, SLOT_HEAD_BYTES, w.allocator)
	}
	if cap(p.headers) > SLOT_HEADERS {
		delete(p.headers)
		p.headers, _ = make([dynamic]parse.Header, 0, SLOT_HEADERS, w.allocator)
	}
	if cap(p.body) > SLOT_BODY_BYTES {
		delete(p.body)
		p.body, _ = make([dynamic]u8, 0, SLOT_BODY_BYTES, w.allocator)
	}
}

// worker_discard_pending frees an idle slot; the caller takes it off the free list.
@(private)
worker_discard_pending :: proc(w: ^Loop_Worker($S), p: ^Pending_Req) {
	i := p.index
	unordered_remove(&w.pending_all, i)
	if i < len(w.pending_all) {
		w.pending_all[i].index = i
	}
	worker_free_pending(w, p)
}

@(private)
worker_cleanup_pool :: proc(w: ^Loop_Worker($S)) {
	for p in w.pending_all {
		if p == nil {
			continue
		}
		worker_free_pending(w, p)
	}
	delete(w.pending_all)
	w.pending_all = nil
	w.pending_free = nil
}
