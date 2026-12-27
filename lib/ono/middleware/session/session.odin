package session

@(require) import "core:mem"

// config_check fills defaults and returns the key count or a problem text.
@(private, require_results)
config_check :: proc(cfg: ^Config) -> (count: int, problem: string) {
	if int(cfg.store) > int(Store.Redis) {
		return 0, "invalid session store"
	}
	if cfg.store == .Redis && cfg.redis == nil {
		return 0, "the Redis store needs a redis_store.Store"
	}
	if cfg.store != .Redis && cfg.redis != nil {
		return 0, "the redis setting belongs to the Redis store"
	}
	if cfg.cookie_name == "" {
		cfg.cookie_name = "session"
	}
	if cfg.path == "" {
		cfg.path = "/"
	}
	if cfg.same_site == "" {
		cfg.same_site = "Lax"
	}
	if cfg.same_site != "Lax" && cfg.same_site != "Strict" && cfg.same_site != "None" {
		return 0, "invalid SameSite setting"
	}
	if cfg.same_site == "None" && cfg.insecure {
		return 0, "SameSite=None requires Secure"
	}
	if len(cfg.cookie_name) > 256 || len(cfg.path) > 512 || len(cfg.domain) > 256 {
		return 0, "cookie setting is too long"
	}
	for ch in transmute([]u8)cfg.cookie_name {
		if !header_token_char(ch) {
			return 0, "invalid cookie name"
		}
	}
	fields := [?]string{cfg.path, cfg.domain}
	for s in fields {
		for ch in transmute([]u8)s {
			if ch < 0x21 || ch >= 0x7f || ch == ';' {
				return 0, "invalid cookie path or domain"
			}
		}
	}
	if cfg.lifetime_seconds < 0 || cfg.idle_seconds < 0 || cfg.max_sessions < 0 || cfg.max_bytes < 0 {
		return 0, "negative session limit"
	}
	if cfg.lifetime_seconds == 0 {
		cfg.lifetime_seconds = 86400
	}
	if cfg.max_sessions == 0 {
		cfg.max_sessions = 1024
	}
	if cfg.max_bytes == 0 {
		cfg.max_bytes = 1024 * 1024
	}
	if cfg.max_sessions > 1_000_000 || cfg.max_bytes > 256 * 1024 * 1024 {
		return 0, "session limit is too large"
	}
	if len(cfg.secret) > 0 && len(cfg.secrets) > 0 {
		return 0, "use secret or secrets"
	}
	if len(cfg.secret) > 0 {
		count = 1
	} else {
		count = len(cfg.secrets)
	}
	if count == 0 || count > 16 {
		return 0, "one to sixteen session keys are required"
	}
	return count, ""
}

// session_prepare validates settings and prepares bounded store state.
@(require_results)
prepare :: proc(cfg: Config, env: ^Prepare_Env) -> Prepared {
	cfg := cfg
	count, problem := config_check(&cfg)
	if len(problem) > 0 {
		return Prepared{problem = problem}
	}
	cookie_name, cok := clone_text(cfg.cookie_name, env.allocator)
	path, pok := clone_text(cfg.path, env.allocator)
	domain, dok := clone_text(cfg.domain, env.allocator)
	same_site, sok := clone_text(cfg.same_site, env.allocator)
	if !cok || !pok || !dok || !sok {
		return Prepared{problem = "out of memory"}
	}
	cfg.cookie_name, cfg.path, cfg.domain, cfg.same_site = cookie_name, path, domain, same_site
	d, p := prepared_new(env, Data)
	if d == nil {
		return p
	}
	keys, err := make([][32]u8, count, env.allocator)
	if err != nil {
		return Prepared{problem = "out of memory"}
	}
	for &key, i in keys {
		secret := cfg.secret if len(cfg.secret) > 0 else cfg.secrets[i]
		if len(secret) != 32 {
			return Prepared{problem = "session keys must contain 32 bytes"}
		}
		copy(key[:], secret)
	}
	cfg.secret, cfg.secrets = nil, nil
	d.config, d.keys = cfg, keys
	// Reserve room for cookie attributes as well as the encrypted envelope.
	available := COOKIE_LIMIT - len(cfg.cookie_name) - len(cfg.path) - len(cfg.domain) - 100
	d.limit = (available / 4) * 3 - COOKIE_OVERHEAD - 16
	if d.limit <= 0 {
		return Prepared{problem = "cookie settings leave no data room"}
	}
	d.loop_slot = -1
	switch cfg.store {
	case .Cookie:
	case .Memory:
		if !memory_init_owned(&d.store, cfg.max_sessions, cfg.max_bytes) {
			return Prepared{problem = "out of memory"}
		}
		d.limit = min(4096, cfg.max_bytes / d.store.shard_count)
		if d.limit <= 0 {
			return Prepared{problem = "cookie settings leave no data room"}
		}
		slot, ok := loop_part_add(env, d, Loop_Part{
			make = loop_make,
			sweep = loop_sweep,
			destroy = loop_destroy,
		})
		if !ok {
			return Prepared{problem = "out of memory"}
		}
		d.loop_slot = slot
	case .Redis:
		d.limit = min(4096, cfg.max_bytes)
		if d.limit <= 0 {
			return Prepared{problem = "cookie settings leave no data room"}
		}
		slot, ok := loop_part_add(env, d, Loop_Part{
			make    = redis_loop_make,
			start   = redis_loop_start,
			destroy = redis_loop_destroy,
		})
		if !ok {
			return Prepared{problem = "out of memory"}
		}
		d.loop_slot = slot
	}
	return Prepared{data = d, destroy = store_destroy}
}

// store_destroy frees the memory store of the prepared session middleware.
@(private)
store_destroy :: proc(data: rawptr) {
	d := (^Data)(data)
	if d == nil {
		return
	}
	memory_destroy(&d.store)
}

// loop_make makes the sweep cursor of one loop.
@(private)
loop_make :: proc(data: rawptr, allocator: mem.Allocator) -> rawptr {
	_ = data
	state, err := new(Loop_State, allocator)
	if err != nil {
		return nil
	}
	return state
}

// loop_sweep removes a small fixed number of expired records per sweep.
@(private)
loop_sweep :: proc(data, state: rawptr) {
	d := (^Data)(data)
	memory_sweep(&d.store, (^Loop_State)(state), now())
}

// loop_destroy frees the sweep cursor of one loop.
@(private)
loop_destroy :: proc(data, state: rawptr, allocator: mem.Allocator) {
	_ = data
	free(state, allocator)
}

// session_run installs request state and the final-answer hook.
run :: #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	d := (^Data)(data)
	if d.config.skip != nil && d.config.skip(c) {
		return next(c)
	}
	head, has_head := value(c, ^Head)
	if !has_head || head == nil {
		herr: mem.Allocator_Error
		head, herr = new(Head, c.arena)
		if herr != nil || !set_value(c, head) {
			return Http_Error{status = 500, message = "out of memory"}
		}
	}
	s, err := new(Request_State, c.arena)
	if err != nil {
		return Http_Error{status = 500, message = "out of memory"}
	}
	s.config = d
	prev_top := head.top
	s.prev_top = prev_top
	s.next_all = head.all
	head.all, head.top = s, s
	s.hook.answer, s.hook.data = answer, s
	hook_link(c, &s.hook)
	if d.config.store == .Memory && d.loop_slot >= 0 && c._loops != nil {
		_ = loop_state(c, d.loop_slot)
	}
	if d.config.store == .Redis && redis_peek(c, s) {
		res, handled := redis_begin_load(c, s)
		if handled {
			if _, is_later := res.(Later); !is_later && !c._stream_open {
				head.top = prev_top
			}
			return res
		}
		// The load could not start and Go_On marked an empty session: fall through.
	}
	res := next(c)
	if _, is_later := res.(Later); !is_later && !c._stream_open {
		head.top = prev_top
	}
	return res
}

