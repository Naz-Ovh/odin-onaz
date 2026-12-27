package ono

IDEMPOTENCY_DEFAULT_HEADER :: "Idempotency-Key"
IDEMPOTENCY_DEFAULT_LIFETIME_SECONDS :: 86400
IDEMPOTENCY_DEFAULT_MAX_BYTES :: 4 * 1024 * 1024

@(private)
IDEMPOTENCY_MAX_KEY_BYTES :: 1024

// Idempotency_Config configures the idempotency middleware. The zero value watches POST requests
// with the Idempotency-Key header, keeps their answers for a day in 4 MiB, and passes requests
// without a key on. required refuses a missing key with 400. methods lists the watched methods;
// empty means POST. scope separates keys by user or tenant. skip passes a request on.
Idempotency_Config :: struct {
	skip:             Skip,
	header:           string,
	required:         bool,
	lifetime_seconds: int,
	max_bytes:        int,
	methods:          []string,
	scope:            proc(r: ^Request) -> string,
}

// idempotency is the idempotency middleware with its zero-value settings.
idempotency :: Idempotency_Config{}

// Idem_Data is the prepared state of the idempotency middleware.
@(private)
Idem_Data :: struct {
	skip:      Skip,
	header:    string,
	required:  bool,
	methods:   []string,
	scope:     proc(r: ^Request) -> string,
	replayed:  Static_Header,
	loop_slot: int,
	store:     Idem_Store,
}

// Idem_Req is the hook data of a running idempotent request in the request arena.
@(private)
Idem_Req :: struct {
	store:    ^Idem_Store,
	shard:    int,
	entry:    u32,
	done:     bool,
	baseline: []Resp_Header,
}

// idempotency_prepare checks the settings and sets up the shared memory store.
@(private)
idempotency_prepare :: proc(cfg: Idempotency_Config, env: ^Prepare_Env) -> Prepared {
	d, p := prepared_new(env, Idem_Data)
	if d == nil {
		return p
	}
	if cfg.lifetime_seconds < 0 {
		return Prepared{problem = "lifetime_seconds must not be negative"}
	}
	if cfg.max_bytes < 0 {
		return Prepared{problem = "max_bytes must not be negative"}
	}
	header := cfg.header if len(cfg.header) > 0 else IDEMPOTENCY_DEFAULT_HEADER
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
	lifetime := cfg.lifetime_seconds if cfg.lifetime_seconds > 0 else IDEMPOTENCY_DEFAULT_LIFETIME_SECONDS
	max_bytes := cfg.max_bytes if cfg.max_bytes > 0 else IDEMPOTENCY_DEFAULT_MAX_BYTES
	if problem := idem_store_prepare(&d.store, lifetime, max_bytes, env); len(problem) > 0 {
		return Prepared{problem = problem}
	}
	ok: bool
	if d.replayed, ok = static_header("Idempotency-Replayed", "true", env.allocator); !ok {
		return Prepared{problem = "out of memory"}
	}
	part := Loop_Part{make = idem_loop_make, sweep = idem_loop_sweep, destroy = idem_loop_destroy}
	slot, sok := loop_part_add(env, d, part)
	if !sok {
		return Prepared{problem = "out of memory"}
	}
	d.loop_slot = slot
	return Prepared{data = d, destroy = idempotency_destroy}
}

// idempotency_destroy frees the entries that the shared store still holds.
@(private)
idempotency_destroy :: proc(data: rawptr) {
	d := (^Idem_Data)(data)
	if d == nil {
		return
	}
	idem_store_destroy(&d.store)
}

// idempotency_run serves a replay, refuses a running or different request, or runs the handler.
@(private)
idempotency_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	d := (^Idem_Data)(data)
	if c == nil {
		return nil
	}
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	if !idem_method_watched(d, c.method) {
		return next(c)
	}
	key_text, auth, cookie := idem_read_headers(c, d.header)
	if len(key_text) == 0 {
		if d.required {
			return Http_Error{status = 400, message = "missing idempotency key"}
		}
		return next(c)
	}
	if len(key_text) > IDEMPOTENCY_MAX_KEY_BYTES {
		return Http_Error{status = 400, message = "idempotency key is too long"}
	}
	scope := d.scope(c) if d.scope != nil else ""
	fingerprint := idem_fingerprint_parts(c, d.store.hash_seed, auth, cookie, d.scope == nil)
	loop := (^Idem_Loop)(loop_state(c, d.loop_slot))
	if late_request_waiting(c) {
		loop = nil // A late request keeps the replay in its arena, not in a loop buffer.
	}
	acquired := idem_acquire(&d.store, scope, key_text, fingerprint, loop, c.arena)
	switch acquired.kind {
	case .New:
		return idempotency_new(c, d, acquired)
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

// idempotency_new installs the hooks that keep the answer of the first request. When the hooks or
// the baseline cannot be set, it refuses the request instead of running it without the guarantee.
@(private)
idempotency_new :: proc(c: ^Ctx($S), d: ^Idem_Data, acquired: Idem_Acquire) -> Res {
	baseline, bok := resp_headers_snapshot(c, c.arena)
	if !bok {
		idem_drop(&d.store, acquired.shard, acquired.entry)
		return Http_Error{status = 500, message = "idempotency hook memory"}
	}
	req, err := new(Idem_Req, c.arena)
	if err != nil {
		idem_drop(&d.store, acquired.shard, acquired.entry)
		return Http_Error{status = 500, message = "idempotency hook memory"}
	}
	req.store = &d.store
	req.entry = acquired.entry
	req.shard = acquired.shard
	req.baseline = baseline
	if !hook_add_answer(c, idempotency_answer, req, idem_move_baseline) {
		idem_drop(&d.store, acquired.shard, acquired.entry)
		return Http_Error{status = 500, message = "idempotency hook memory"}
	}
	if !on_finish(c, idempotency_finish, req) {
		req.done = true
		idem_drop(&d.store, acquired.shard, acquired.entry)
		return Http_Error{status = 500, message = "idempotency hook memory"}
	}
	return next(c)
}

// idem_move_baseline moves head texts in the header snapshot that the idempotency hook keeps.
@(private)
idem_move_baseline :: proc(node: ^Hook_Node, old_lo, old_hi: uintptr, new_base: uintptr) {
	req := (^Idem_Req)(node.data)
	if req == nil {
		return
	}
	rel := Reloc{active = new_base != old_lo, lo = old_lo, hi = old_hi, new_base = new_base}
	for &h in req.baseline {
		relocate_string(&h.name, rel)
		relocate_string(&h.value, rel)
	}
}

// idem_status_kept tells if an answer status may be stored for a repeated key.
@(private)
idem_status_kept :: proc(status: u16) -> bool {
	if status >= 500 {
		return false
	}
	switch status {
	case 401, 403, 408, 409, 425, 429:
		return false
	}
	return true
}

// idem_method_watched tells if the middleware handles this HTTP method.
@(private)
idem_method_watched :: proc(d: ^Idem_Data, method: string) -> bool {
	for watched in d.methods {
		if watched == method {
			return true
		}
	}
	return false
}

// idempotency_answer saves the final answer or drops the entry when it must not be kept.
@(private)
idempotency_answer :: proc(r: ^Request, res: ^Res, data: rawptr) {
	req := (^Idem_Req)(data)
	if req == nil || req.done {
		return
	}
	req.done = true
	body, is_body := res^.(Body)
	if !is_body {
		idem_drop(req.store, req.shard, req.entry)
		return
	}
	status := body.status
	if status == 0 {
		status = 200
	}
	if !idem_status_kept(status) || len(body.data) > req.store.max_bytes {
		idem_drop(req.store, req.shard, req.entry)
		return
	}
	skip := [2]string{"Idempotency-Replayed", "Age"}
	saved, ok := saved_response_build(r, res, req.store.allocator, skip[:], req.baseline)
	if !ok {
		idem_drop(req.store, req.shard, req.entry)
		return
	}
	added := saved_response_bytes(saved)
	if !idem_reserve(req.store, added) {
		saved_response_free(&saved, req.store.allocator)
		idem_drop(req.store, req.shard, req.entry)
		return
	}
	if !idem_complete(req.store, req.shard, req.entry, saved, added) {
		idem_release_bytes(req.store, added)
		saved_response_free(&saved, req.store.allocator)
		idem_drop(req.store, req.shard, req.entry)
	}
}

// idempotency_finish drops an entry whose answer never reached on_answer, such as a stream.
@(private)
idempotency_finish :: proc(r: ^Request, status: u16, body_bytes: int, data: rawptr) {
	_ = r
	_ = status
	_ = body_bytes
	req := (^Idem_Req)(data)
	if req == nil || req.done {
		return
	}
	req.done = true
	idem_drop(req.store, req.shard, req.entry)
}
