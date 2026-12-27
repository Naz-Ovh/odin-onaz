package idempotency

import rstore "onaz:ono/middleware/redis_store"


// Internal: the key header name when Config.header is empty.
DEFAULT_HEADER :: "Idempotency-Key"

// Internal: the kept-answer lifetime when Config.lifetime_seconds is 0, in seconds.
DEFAULT_LIFETIME_SECONDS :: 86400

// Internal: the store size when Config.max_bytes is 0, in bytes.
DEFAULT_MAX_BYTES :: 4 * 1024 * 1024

// Internal: the longest idempotency key that is watched, in bytes.
MAX_KEY_BYTES :: 1024

// Config configures the idempotency middleware. The zero value watches POST requests
// with the Idempotency-Key header, keeps their answers for a day in 4 MiB, and passes requests
// without a key on. required refuses a missing key with 400. methods lists the watched methods;
// empty means POST. scope separates keys by user or tenant. skip passes a request on.

// idempotency is the idempotency middleware with its zero-value settings.

// Data is the prepared state of the idempotency middleware.
Data :: struct {
	skip:             Skip,
	header:           string,
	required:         bool,
	methods:          []string,
	scope:            proc(r: ^Request) -> string,
	replayed:         Static_Header,
	loop_slot:        int,
	store:            Store,
	redis:            ^rstore.Store, // nil keeps the memory store.
	lifetime_seconds: int,
	max_bytes:        int,
}

// Req is the hook data of a running idempotent request in the request arena.
Req :: struct {
	store:    ^Store,
	shard:    int,
	entry:    u32,
	done:     bool,
	baseline: []Resp_Header,
}

// idempotency_prepare checks the settings and sets up the shared memory store, unless a Redis store is set.
prepare :: proc(cfg: Config, env: ^Prepare_Env) -> Prepared {
	d, p := prepared_new(env, Data)
	if d == nil {
		return p
	}
	if cfg.lifetime_seconds < 0 {
		return Prepared{problem = "lifetime_seconds must not be negative"}
	}
	if cfg.max_bytes < 0 {
		return Prepared{problem = "max_bytes must not be negative"}
	}
	header := cfg.header if len(cfg.header) > 0 else DEFAULT_HEADER
	if len(header) == 0 {
		return Prepared{problem = "the header name must not be empty"}
	}
	for ch in transmute([]u8)header {
		if !header_token_char(ch) {
			return Prepared{problem = "the header name has a character that is not allowed"}
		}
	}
	header_bytes, hok := saved_copy_slice(transmute([]u8)header, env.allocator)
	if !hok {
		return Prepared{problem = "out of memory"}
	}
	d.header = string(header_bytes)
	d.skip = cfg.skip
	d.required = cfg.required
	d.scope = cfg.scope
	methods: []string
	if len(cfg.methods) == 0 {
		list, err := make([]string, 1, env.allocator)
		if err != nil {
			return Prepared{problem = "out of memory"}
		}
		list[0] = "POST"
		methods = list
	} else {
		list, err := make([]string, len(cfg.methods), env.allocator)
		if err != nil {
			return Prepared{problem = "out of memory"}
		}
		for method, i in cfg.methods {
			if len(method) == 0 {
				return Prepared{problem = "a method must not be empty"}
			}
			for ch in transmute([]u8)method {
				if !header_token_char(ch) {
					return Prepared{problem = "a method has a character that is not allowed"}
				}
			}
			buf, mok := saved_copy_slice(transmute([]u8)method, env.allocator)
			if !mok {
				return Prepared{problem = "out of memory"}
			}
			list[i] = string(buf)
		}
		methods = list
	}
	d.methods = methods
	lifetime := cfg.lifetime_seconds if cfg.lifetime_seconds > 0 else DEFAULT_LIFETIME_SECONDS
	max_bytes := cfg.max_bytes if cfg.max_bytes > 0 else DEFAULT_MAX_BYTES
	d.redis = cfg.redis
	d.lifetime_seconds = lifetime
	d.max_bytes = max_bytes
	if cfg.redis == nil {
		if problem := store_prepare(&d.store, lifetime, max_bytes, env); len(problem) > 0 {
			return Prepared{problem = problem}
		}
	}
	ok: bool
	if d.replayed, ok = static_header("Idempotency-Replayed", "true", env.allocator); !ok {
		return Prepared{problem = "out of memory"}
	}
	part := Loop_Part{make = loop_make, start = loop_start, sweep = loop_sweep, destroy = loop_destroy}
	slot, sok := loop_part_add(env, d, part)
	if !sok {
		return Prepared{problem = "out of memory"}
	}
	d.loop_slot = slot
	return Prepared{data = d, destroy = destroy}
}

// destroy frees the entries that the shared store still holds.
destroy :: proc(data: rawptr) {
	d := (^Data)(data)
	if d == nil {
		return
	}
	store_destroy(&d.store)
}

// idempotency_run serves a replay, refuses a running or different request, or runs the handler.
run :: #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res, $waiting: proc(c: ^C) -> bool) -> Res {
	d := (^Data)(data)
	if c == nil {
		return nil
	}
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	if !method_watched(d, c.method) {
		return next(c)
	}
	key_text, auth, cookie := read_headers(c, d.header)
	if len(key_text) == 0 {
		if d.required {
			return Http_Error{status = 400, message = "missing idempotency key"}
		}
		return next(c)
	}
	if len(key_text) > MAX_KEY_BYTES {
		return Http_Error{status = 400, message = "idempotency key is too long"}
	}
	scope := d.scope(c) if d.scope != nil else ""
	if d.redis != nil {
		fp := fingerprint_parts(c, REDIS_FINGERPRINT_SEED, auth, cookie, d.scope == nil)
		return run_redis_claim(c, d, scope, key_text, fp, next)
	}
	fingerprint := fingerprint_parts(c, d.store.hash_seed, auth, cookie, d.scope == nil)
	loop := (^Loop)(loop_state(c, d.loop_slot))
	if waiting(c) {
		loop = nil // A late request keeps the replay in its arena, not in a loop buffer.
	}
	acquired := acquire(&d.store, scope, key_text, fingerprint, loop, c.arena)
	switch acquired.kind {
	case .New:
		return run_new(c, d, acquired, next)
	case .Replay:
		body := saved_response_body(c, acquired.saved)
		_ = header_static(c, d.replayed)
		return body
	case .In_Progress:
		return Http_Error{status = 409, message = "idempotency key is in progress"}
	case .Conflict:
		return Http_Error{status = 422, message = "idempotency key conflict"}
	case .Full:
		return Http_Error{status = 503, message = "idempotency storage is full"}
	case .Error:
		return Http_Error{status = 500, message = "idempotency store error"}
	}
	return next(c)
}

// new installs the hooks that keep the answer of the first request. When the hooks or
// the baseline cannot be set, it refuses the request instead of running it without the guarantee.
run_new :: #force_inline proc(c: ^$C, d: ^Data, acquired: Acquire, $next: proc(c: ^C) -> Res) -> Res {
	baseline, bok := resp_headers_snapshot(c, c.arena)
	if !bok {
		drop(&d.store, acquired.shard, acquired.entry)
		return Http_Error{status = 500, message = "idempotency hook memory"}
	}
	req, err := new(Req, c.arena)
	if err != nil {
		drop(&d.store, acquired.shard, acquired.entry)
		return Http_Error{status = 500, message = "idempotency hook memory"}
	}
	req.store = &d.store
	req.entry = acquired.entry
	req.shard = acquired.shard
	req.baseline = baseline
	if !hook_add_answer(c, answer, req, move_baseline) {
		drop(&d.store, acquired.shard, acquired.entry)
		return Http_Error{status = 500, message = "idempotency hook memory"}
	}
	if !on_finish(c, finish, req) {
		req.done = true
		drop(&d.store, acquired.shard, acquired.entry)
		return Http_Error{status = 500, message = "idempotency hook memory"}
	}
	return next(c)
}

// move_baseline moves head texts in the header snapshot that the idempotency hook keeps.
move_baseline :: proc(node: ^Hook_Node, old_lo, old_hi: uintptr, new_base: uintptr) {
	req := (^Req)(node.data)
	if req == nil {
		return
	}
	rel := Reloc{active = new_base != old_lo, lo = old_lo, hi = old_hi, new_base = new_base}
	for &h in req.baseline {
		relocate_string(&h.name, rel)
		relocate_string(&h.value, rel)
	}
}

// status_kept tells if an answer status may be stored for a repeated key.
status_kept :: proc(status: u16) -> bool {
	if status >= 500 {
		return false
	}
	switch status {
	case 401, 403, 408, 409, 425, 429:
		return false
	}
	return true
}

// method_watched tells if the middleware handles this HTTP method.
method_watched :: proc(d: ^Data, method: string) -> bool {
	for watched in d.methods {
		if watched == method {
			return true
		}
	}
	return false
}

// answer saves the final answer or drops the entry when it must not be kept.
answer :: proc(r: ^Request, res: ^Res, data: rawptr) {
	req := (^Req)(data)
	if req == nil || req.done {
		return
	}
	req.done = true
	body, is_body := res^.(Body)
	if !is_body {
		drop(req.store, req.shard, req.entry)
		return
	}
	status := body.status
	if status == 0 {
		status = 200
	}
	if !status_kept(status) || len(body.data) > req.store.max_bytes {
		drop(req.store, req.shard, req.entry)
		return
	}
	skip := [2]string{"Idempotency-Replayed", "Age"}
	saved, ok := saved_response_build(r, res, req.store.allocator, skip[:], req.baseline)
	if !ok {
		drop(req.store, req.shard, req.entry)
		return
	}
	added := saved_response_bytes(saved)
	if !reserve(req.store, added) {
		saved_response_free(&saved, req.store.allocator)
		drop(req.store, req.shard, req.entry)
		return
	}
	if !complete(req.store, req.shard, req.entry, saved, added) {
		release_bytes(req.store, added)
		saved_response_free(&saved, req.store.allocator)
		drop(req.store, req.shard, req.entry)
	}
}

// finish drops an entry whose answer never reached on_answer, such as a stream.
finish :: proc(r: ^Request, status: u16, body_bytes: int, data: rawptr) {
	_ = r
	_ = status
	_ = body_bytes
	req := (^Req)(data)
	if req == nil || req.done {
		return
	}
	req.done = true
	drop(req.store, req.shard, req.entry)
}
