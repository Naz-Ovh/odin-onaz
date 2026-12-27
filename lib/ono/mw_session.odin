package ono

import "core:encoding/endian"
import "core:mem"
import "core:time"

// Session_Store selects where session data lives.
Session_Store :: enum u8 {
	Cookie,
	Memory,
}

// Session_Config configures encrypted session cookies and optional shared memory storage.
Session_Config :: struct {
	store:            Session_Store,
	secret:           []u8,
	secrets:          [][]u8,
	cookie_name:      string,
	path:             string,
	domain:           string,
	same_site:        string,
	insecure:         bool,
	lifetime_seconds: int,
	idle_seconds:     int,
	max_sessions:     int,
	max_bytes:        int,
	skip:             Skip,
}

@(private)
Session_Data :: struct {
	config:    Session_Config,
	keys:      [][32]u8,
	store:     Session_Memory,
	limit:     int,
	loop_slot: int,
}

@(private)
Session_Request :: struct {
	hook:       Hook_Node,
	config:     ^Session_Data,
	data:       []u8,
	length:     int,
	id:          [32]u8,
	stale_id:    [32]u8,
	absolute:    u64,
	expires:     u64,
	loaded:      bool,
	failed:      bool,
	dirty:       bool,
	destroyed:   bool,
	renew:       bool,
	has_cookie:  bool,
	drop_stale:  bool,
	next_all:    ^Session_Request,
}

// Session_Head keeps the active session and every session of this request, for mounted apps.
@(private)
Session_Head :: struct {
	top: ^Session_Request,
	all: ^Session_Request,
}

// Session_Loop_State is the sweep cursor of one loop.
@(private)
Session_Loop_State :: struct {
	cursors: [SESSION_MEMORY_SHARDS]int,
}

// session_config_check fills defaults and returns the key count or a problem text.
@(private, require_results)
session_config_check :: proc(cfg: ^Session_Config) -> (count: int, problem: string) {
	if int(cfg.store) > int(Session_Store.Memory) {
		return 0, "invalid session store"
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
@(private, require_results)
session_prepare :: proc(cfg: Session_Config, env: ^Prepare_Env) -> Prepared {
	cfg := cfg
	count, problem := session_config_check(&cfg)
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
	d, p := prepared_new(env, Session_Data)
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
	available := SESSION_COOKIE_LIMIT - len(cfg.cookie_name) - len(cfg.path) - len(cfg.domain) - 100
	d.limit = (available / 4) * 3 - SESSION_COOKIE_OVERHEAD - 16
	if d.limit <= 0 {
		return Prepared{problem = "cookie settings leave no data room"}
	}
	d.loop_slot = -1
	switch cfg.store {
	case .Cookie:
	case .Memory:
		if !session_memory_init_owned(&d.store, cfg.max_sessions, cfg.max_bytes) {
			return Prepared{problem = "out of memory"}
		}
		d.limit = min(4096, cfg.max_bytes / d.store.shard_count)
		if d.limit <= 0 {
			return Prepared{problem = "cookie settings leave no data room"}
		}
		slot, ok := loop_part_add(env, d, Loop_Part{
			make = session_loop_make,
			sweep = session_loop_sweep,
			destroy = session_loop_destroy,
		})
		if !ok {
			return Prepared{problem = "out of memory"}
		}
		d.loop_slot = slot
	}
	return Prepared{data = d, destroy = session_store_destroy}
}

// session_store_destroy frees the memory store of the prepared session middleware.
@(private)
session_store_destroy :: proc(data: rawptr) {
	d := (^Session_Data)(data)
	if d == nil {
		return
	}
	session_memory_destroy(&d.store)
}

// session_loop_make makes the sweep cursor of one loop.
@(private)
session_loop_make :: proc(data: rawptr, allocator: mem.Allocator) -> rawptr {
	_ = data
	state, err := new(Session_Loop_State, allocator)
	if err != nil {
		return nil
	}
	return state
}

// session_loop_sweep removes a small fixed number of expired records per sweep.
@(private)
session_loop_sweep :: proc(data, state: rawptr) {
	d := (^Session_Data)(data)
	session_memory_sweep(&d.store, (^Session_Loop_State)(state), session_now())
}

// session_loop_destroy frees the sweep cursor of one loop.
@(private)
session_loop_destroy :: proc(data, state: rawptr, allocator: mem.Allocator) {
	_ = data
	free(state, allocator)
}

// session_run installs request state and the final-answer hook.
@(private)
session_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	d := (^Session_Data)(data)
	if d.config.skip != nil && d.config.skip(c) {
		return next(c)
	}
	head, has_head := value(c, ^Session_Head)
	if !has_head || head == nil {
		herr: mem.Allocator_Error
		head, herr = new(Session_Head, c.arena)
		if herr != nil || !set_value(c, head) {
			return Http_Error{status = 500, message = "out of memory"}
		}
	}
	s, err := new(Session_Request, c.arena)
	if err != nil {
		return Http_Error{status = 500, message = "out of memory"}
	}
	s.config = d
	prev_top := head.top
	s.next_all = head.all
	head.all, head.top = s, s
	s.hook.answer, s.hook.data = session_answer, s
	hook_link(c, &s.hook)
	if d.config.store == .Memory && d.loop_slot >= 0 {
		_ = loop_state(c, d.loop_slot)
	}
	res := next(c)
	if _, is_later := res.(Later); !is_later {
		head.top = prev_top
	}
	return res
}

// session_state finds the active session that the middleware installed.
@(private)
session_state :: proc(r: ^Request) -> ^Session_Request {
	head, ok := value(r, ^Session_Head)
	if !ok || head == nil {
		return nil
	}
	return head.top
}

// session_stream_begin saves every session before the first byte of a streamed answer.
@(private)
session_stream_begin :: proc(r: ^Request) -> bool {
	head, ok := value(r, ^Session_Head)
	if !ok || head == nil {
		return true
	}
	for s := head.all; s != nil; s = s.next_all {
		if !session_save(r, s) {
			return false
		}
	}
	return true
}

// session_now returns wall-clock seconds, clamped at zero.
@(private)
session_now :: proc() -> u64 {
	return u64(max(time.time_to_unix(time.now()), 0))
}

// session_cookie_value accepts exactly one cookie of the configured name.
@(private)
session_cookie_value :: proc(r: ^Request, name: string) -> (string, bool) {
	result := ""
	count := 0
	for h in r.req_headers {
		if !eq_ci_ascii(h.name, "Cookie") {
			continue
		}
		s := h.value
		for len(s) > 0 {
			end := 0
			for end < len(s) && s[end] != ';' {
				end += 1
			}
			part := trim_ows(s[:end])
			sep := 0
			for sep < len(part) && part[sep] != '=' {
				sep += 1
			}
			if sep < len(part) && trim_ows(part[:sep]) == name {
				count += 1
				result = part[sep + 1:]
			}
			if end == len(s) {
				break
			}
			s = s[end + 1:]
		}
	}
	return result, count == 1
}

// session_load reads and validates state on first use.
@(private, require_results)
session_load :: proc(r: ^Request, s: ^Session_Request) -> bool {
	if s.loaded {
		return s.data != nil
	}
	s.loaded = true
	buf, err := make([]u8, s.config.limit, r.arena)
	if err != nil {
		s.failed = true
		return false
	}
	s.data = buf
	encoded, found := session_cookie_value(r, s.config.config.cookie_name)
	if !found {
		return true
	}
	now := session_now()
	// Only the len(cipher) bytes written by session_cookie_open are read.
	plain: [SESSION_COOKIE_LIMIT]u8 = ---
	n, ok := session_cookie_open(s.config.config.cookie_name, encoded, s.config.keys, now, plain[:])
	if !ok || n < 16 {
		return true
	}
	absolute, aok := endian.get_u64(plain[:8], .Big)
	expires, eok := endian.get_u64(plain[8:16], .Big)
	if !aok || !eok || absolute <= now || expires <= now || expires > absolute {
		return true
	}
	content := plain[16:n]
	if s.config.config.store == .Memory {
		if len(content) != len(s.id) {
			return true
		}
		copy(s.id[:], content)
		s.length, ok = session_memory_get(&s.config.store, &s.id, now, s.data)
		if !ok {
			s.length = 0
			return true
		}
	} else {
		if len(content) > len(s.data) {
			return true
		}
		s.length = copy(s.data, content)
	}
	if !session_data_valid(s.data[:s.length]) {
		s.length = 0
		return true
	}
	s.absolute, s.expires, s.has_cookie = absolute, expires, true
	window := s.config.config.idle_seconds
	if window == 0 {
		window = s.config.config.lifetime_seconds
	}
	if expires - now <= u64(window / 2) && expires < absolute {
		s.dirty = true
	}
	return true
}


