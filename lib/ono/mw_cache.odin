package ono

import "core:mem"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"

CACHE_DEFAULT_MAX_AGE_SECONDS :: 60
CACHE_DEFAULT_MAX_BYTES :: 4 * 1024 * 1024
CACHE_DEFAULT_MAX_ENTRY_BYTES :: 1024 * 1024

@(private)
CACHE_PURGE_LOG_MAX :: 16

@(private)
CACHE_PURGE_PREFIX_MAX :: 256

// Cache_Config configures the response cache. The zero value keeps 200 answers of GET for 60
// seconds in 4 MiB per loop, each answer up to 1 MiB, and sends X-Cache: HIT or MISS.
// key and vary extend the key; the key always holds method, host, path, query and the encoding.
// statuses lists the answer codes that may be stored (200 when empty). With share_private,
// requests that carry Authorization or Cookie use the cache, and their values are in the key.
// no_x_cache turns the X-Cache header off. skip passes a request to the handler without caching.
Cache_Config :: struct {
	skip:            Skip,
	max_age_seconds: int,
	max_bytes:       int,
	max_entry_bytes: int,
	key:             proc(r: ^Request) -> string,
	vary:            []string,
	statuses:        []u16,
	share_private:   bool,
	no_x_cache:      bool,
}

// cache is the response cache with its zero-value settings.
cache :: Cache_Config{}

// Cache_Purge_Entry is one pending cache_purge request in the fixed purge log.
@(private)
Cache_Purge_Entry :: struct {
	seq:        u64,
	all:        bool,
	prefix_len: int,
	prefix:     [CACHE_PURGE_PREFIX_MAX]u8,
}

// Cache_Data is the prepared state of the response cache.
@(private)
Cache_Data :: struct {
	skip:            Skip,
	max_age_seconds: int,
	max_bytes:       int,
	max_entry_bytes: int,
	key:             proc(r: ^Request) -> string,
	vary:            []string,
	statuses:        []u16,
	share_private:   bool,
	no_x_cache:      bool,
	hit:             Static_Header,
	miss:            Static_Header,
	age_zero:        Static_Header,
	loop_slot:       int,
	bucket_count:    int,
	purge_mu:        sync.Mutex,
	purge_log:       [CACHE_PURGE_LOG_MAX]Cache_Purge_Entry,
	purge_log_len:   int,
	purge_seq:       u64,
	purge_epoch:     u64, // Atomic: read with Acquire on the loop, written with Release.
}

// Cache_Req is the hook data of a cache miss in the request arena.
@(private)
Cache_Req :: struct {
	d:           ^Cache_Data,
	store:       ^Cache_Store,
	info:        Cache_Key_Info,
	baseline:    []Resp_Header,
	purge_epoch: u64,
}

// Cache_CC is the part of Cache-Control that decides whether an answer may be kept.
@(private)
Cache_CC :: struct {
	no_store:    bool,
	private:     bool,
	no_cache:    bool,
	has_max_age: bool,
	max_age:     int,
}

// cache_prepare checks the settings, copies the lists and builds the fixed headers.
@(private)
cache_prepare :: proc(cfg: Cache_Config, env: ^Prepare_Env) -> Prepared {
	d, p := prepared_new(env, Cache_Data)
	if d == nil {
		return p
	}
	if cfg.max_age_seconds < 0 {
		return Prepared{problem = "max_age_seconds must not be negative"}
	}
	if cfg.max_bytes < 0 {
		return Prepared{problem = "max_bytes must not be negative"}
	}
	if cfg.max_entry_bytes < 0 {
		return Prepared{problem = "max_entry_bytes must not be negative"}
	}
	d.skip = cfg.skip
	d.max_age_seconds = cfg.max_age_seconds if cfg.max_age_seconds > 0 else CACHE_DEFAULT_MAX_AGE_SECONDS
	d.max_bytes = cfg.max_bytes if cfg.max_bytes > 0 else CACHE_DEFAULT_MAX_BYTES
	d.max_entry_bytes = cfg.max_entry_bytes if cfg.max_entry_bytes > 0 else CACHE_DEFAULT_MAX_ENTRY_BYTES
	if d.max_entry_bytes > d.max_bytes {
		d.max_entry_bytes = d.max_bytes
	}
	d.key = cfg.key
	d.share_private = cfg.share_private
	d.no_x_cache = cfg.no_x_cache
	if problem := cache_vary_prepare(d, cfg.vary, env); len(problem) > 0 {
		return Prepared{problem = problem}
	}
	if problem := cache_statuses_prepare(d, cfg.statuses, env); len(problem) > 0 {
		return Prepared{problem = problem}
	}
	if !d.no_x_cache {
		ok: bool
		if d.hit, ok = static_header("X-Cache", "HIT", env.allocator); !ok {
			return Prepared{problem = "out of memory"}
		}
		if d.miss, ok = static_header("X-Cache", "MISS", env.allocator); !ok {
			return Prepared{problem = "out of memory"}
		}
	}
	age_ok: bool
	if d.age_zero, age_ok = static_header("Age", "0", env.allocator); !age_ok {
		return Prepared{problem = "out of memory"}
	}
	d.bucket_count = cache_bucket_count(d.max_bytes)
	part := Loop_Part{make = cache_loop_make, sweep = cache_loop_sweep, destroy = cache_loop_destroy}
	slot, lok := loop_part_add(env, d, part)
	if !lok {
		return Prepared{problem = "out of memory"}
	}
	d.loop_slot = slot
	return Prepared{data = d, purge = cache_purge_one}
}

// cache_loop_make makes the cache store of one loop.
@(private)
cache_loop_make :: proc(data: rawptr, allocator: mem.Allocator) -> rawptr {
	return cache_store_make(data, allocator)
}

// cache_loop_sweep frees a bounded step of expired answers on the loop thread.
@(private)
cache_loop_sweep :: proc(data, state: rawptr) {
	_ = data
	if state != nil {
		cache_store_sweep((^Cache_Store)(state))
	}
}

// cache_loop_destroy frees the cache store of one loop.
@(private)
cache_loop_destroy :: proc(data, state: rawptr, allocator: mem.Allocator) {
	cache_store_destroy(data, state, allocator)
}

// cache_vary_prepare copies and checks the configured vary header names.
@(private)
cache_vary_prepare :: proc(d: ^Cache_Data, vary: []string, env: ^Prepare_Env) -> string {
	if len(vary) == 0 {
		return ""
	}
	list, err := make([]string, len(vary), env.allocator)
	if err != nil {
		return "out of memory"
	}
	for name, i in vary {
		if len(name) == 0 {
			return "a vary header name must not be empty"
		}
		for ch in transmute([]u8)name {
			if !header_token_char(ch) {
				return "a vary header name has a character that is not allowed"
			}
		}
		for j in 0 ..< i {
			if eq_ci_ascii(list[j], name) {
				return "a vary header is listed twice"
			}
		}
		buf, ok := saved_copy_slice(transmute([]u8)name, env.allocator)
		if !ok {
			return "out of memory"
		}
		list[i] = string(buf)
	}
	d.vary = list
	return ""
}

// cache_statuses_prepare copies and checks the answer codes that may be stored.
@(private)
cache_statuses_prepare :: proc(d: ^Cache_Data, statuses: []u16, env: ^Prepare_Env) -> string {
	if len(statuses) == 0 {
		list, err := make([]u16, 1, env.allocator)
		if err != nil {
			return "out of memory"
		}
		list[0] = 200
		d.statuses = list
		return ""
	}
	list, err := make([]u16, len(statuses), env.allocator)
	if err != nil {
		return "out of memory"
	}
	for status, i in statuses {
		if status < 100 || status > 599 {
			return "a status code must be between 100 and 599"
		}
		list[i] = status
	}
	d.statuses = list
	return ""
}

// cache_bucket_count picks a power-of-two hash table size for the store.
@(private)
cache_bucket_count :: proc(max_bytes: int) -> int {
	want := max_bytes / 512
	if want < 16 {
		want = 16
	}
	count := 16
	for count < want && count < 4096 {
		count <<= 1
	}
	return count
}

// cache_run serves a stored answer or installs the answer hook that stores a miss.
@(private)
cache_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	d := (^Cache_Data)(data)
	if c == nil {
		return nil
	}
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	if c.method != "GET" && c.method != "HEAD" {
		return next(c)
	}
	if !d.share_private && (len(req_header(c, "Authorization")) > 0 || len(req_header(c, "Cookie")) > 0) {
		if !d.no_x_cache {
			_ = header_static(c, d.miss)
		}
		return next(c)
	}
	store := (^Cache_Store)(loop_state(c, d.loop_slot))
	if store == nil {
		return next(c)
	}
	cache_apply_purges(d, store)
	info, ok := cache_key_build(store, d, c)
	if !ok {
		return next(c)
	}
	now := time.tick_now()
	if handle, hit := cache_store_lookup(store, info, now); hit {
		entry := cache_entry_at(store, handle)
		body := saved_response_body(c, entry.saved)
		if !d.no_x_cache {
			_ = header_static(c, d.hit)
		}
		cache_set_age(c, d, store, entry, now)
		return body
	}
	key_copy, cok := make([]u8, len(info.key), c.arena)
	if cok != nil {
		if !d.no_x_cache {
			_ = header_static(c, d.miss)
		}
		return next(c)
	}
	copy(key_copy, info.key)
	info.key = key_copy
	baseline, bok := resp_headers_snapshot(c, c.arena)
	if !bok {
		if !d.no_x_cache {
			_ = header_static(c, d.miss)
		}
		return next(c)
	}
	req, err := new(Cache_Req, c.arena)
	if err != nil {
		if !d.no_x_cache {
			_ = header_static(c, d.miss)
		}
		return next(c)
	}
	req.d = d
	req.store = store
	req.info = info
	req.baseline = baseline
	req.purge_epoch = sync.atomic_load_explicit(&d.purge_epoch, .Acquire)
	if !hook_add_answer(c, cache_answer, req, cache_move_baseline) {
		if !d.no_x_cache {
			_ = header_static(c, d.miss)
		}
		return next(c)
	}
	if !d.no_x_cache {
		_ = header_static(c, d.miss)
	}
	return next(c)
}

// cache_answer stores a storable answer of a miss and sets X-Cache: MISS.
@(private)
cache_answer :: proc(r: ^Request, res: ^Res, data: rawptr) {
	req := (^Cache_Req)(data)
	d := req.d
	ttl, storable := cache_response_storable(d, r, res)
	purged := sync.atomic_load_explicit(&d.purge_epoch, .Acquire) != req.purge_epoch
	if storable && !purged {
		skip := [2]string{"X-Cache", "Age"}
		saved, ok := saved_response_build(r, res, req.store.allocator, skip[:], req.baseline)
		if ok {
			if !cache_store_insert(req.store, d, req.info, saved, ttl) {
				saved_response_free(&saved, req.store.allocator)
			}
		}
	}
	if !d.no_x_cache {
		_ = header_static(r, d.miss)
	}
}

// cache_move_baseline moves head texts in the header snapshot that the cache hook keeps.
@(private)
cache_move_baseline :: proc(node: ^Hook_Node, old_lo, old_hi: uintptr, new_base: uintptr) {
	req := (^Cache_Req)(node.data)
	if req == nil {
		return
	}
	rel := Reloc{active = new_base != old_lo, lo = old_lo, hi = old_hi, new_base = new_base}
	for &h in req.baseline {
		relocate_string(&h.name, rel)
		relocate_string(&h.value, rel)
	}
}

// cache_answer_is_personal tells if an answer belongs to one request only: its page may hold the CSP nonce.
@(private)
cache_answer_is_personal :: proc(r: ^Request) -> bool {
	return len(csp_nonce(r)) > 0
}

// cache_response_storable checks the answer headers and returns its lifetime in seconds.
@(private)
cache_response_storable :: proc(d: ^Cache_Data, r: ^Request, res: ^Res) -> (ttl: int, ok: bool) {
	if r.method != "GET" || cache_answer_is_personal(r) {
		return 0, false
	}
	body, is_body := res^.(Body)
	if !is_body {
		return 0, false
	}
	status := body.status
	if status == 0 {
		status = 200
	}
	status_ok := false
	for allowed in d.statuses {
		if allowed == status {
			status_ok = true
			break
		}
	}
	if !status_ok {
		return 0, false
	}
	cc: Cache_CC
	for h in resp_headers(r) {
		if eq_ci_ascii(h.name, "Set-Cookie") {
			return 0, false
		}
		if eq_ci_ascii(h.name, "Cache-Control") {
			cache_scan_cc(h.value, &cc)
			if cc.no_store || cc.private || cc.no_cache {
				return 0, false
			}
		}
		if eq_ci_ascii(h.name, "Vary") && !cache_vary_allowed(d, h.value) {
			return 0, false
		}
	}
	ttl = d.max_age_seconds
	if cc.has_max_age {
		if cc.max_age <= 0 {
			return 0, false
		}
		if cc.max_age < ttl {
			ttl = cc.max_age
		}
	}
	if ttl <= 0 {
		return 0, false
	}
	return ttl, true
}

// cache_scan_cc reads Cache-Control directives from one header value.
@(private)
cache_scan_cc :: proc(value: string, out: ^Cache_CC) {
	i := 0
	for i <= len(value) {
		j := i
		for j < len(value) && value[j] != ',' {
			j += 1
		}
		part := trim_ows(value[i:j])
		if len(part) > 0 {
			name, arg := part, ""
			if eq := strings.index_byte(part, '='); eq >= 0 {
				name = trim_ows(part[:eq])
				arg = trim_ows(part[eq + 1:])
			}
			switch {
			case eq_ci_ascii(name, "no-store"):
				out.no_store = true
			case eq_ci_ascii(name, "private"):
				out.private = true
			case eq_ci_ascii(name, "no-cache"):
				out.no_cache = true
			case eq_ci_ascii(name, "max-age"):
				if len(arg) >= 2 && arg[0] == '"' && arg[len(arg) - 1] == '"' {
					arg = arg[1:len(arg) - 1]
				}
				value_i64, parsed := strconv.parse_i64_of_base(arg, 10)
				if parsed && value_i64 >= 0 && value_i64 <= i64(max(int)) {
					v := int(value_i64)
					if !out.has_max_age || v < out.max_age {
						out.has_max_age, out.max_age = true, v
					}
				}
			}
		}
		if j >= len(value) {
			break
		}
		i = j + 1
	}
}

// cache_vary_allowed tells if every token of a Vary answer header is covered by the key.
@(private)
cache_vary_allowed :: proc(d: ^Cache_Data, value: string) -> bool {
	i := 0
	for i <= len(value) {
		j := i
		for j < len(value) && value[j] != ',' {
			j += 1
		}
		token := trim_ows(value[i:j])
		if len(token) > 0 {
			if token == "*" {
				return false
			}
			if !cache_vary_known(d, token) {
				return false
			}
		}
		if j >= len(value) {
			break
		}
		i = j + 1
	}
	return true
}

// cache_vary_known tells if a Vary token is in the key.
@(private)
cache_vary_known :: proc(d: ^Cache_Data, token: string) -> bool {
	if eq_ci_ascii(token, "Accept-Encoding") || eq_ci_ascii(token, "Authorization") ||
	   eq_ci_ascii(token, "Cookie") {
		return true
	}
	for name in d.vary {
		if eq_ci_ascii(token, name) {
			return true
		}
	}
	return false
}

// cache_set_age sets the Age header of a hit. Age 0 uses the prepared header, so a fresh hit
// needs no formatting or arena memory.
@(private)
cache_set_age :: proc(r: ^Request, d: ^Cache_Data, store: ^Cache_Store, entry: ^Cache_Entry, now: time.Tick) {
	elapsed := time.tick_diff(entry.stored, now)
	if elapsed < time.Second {
		_ = header_static(r, d.age_zero)
		return
	}
	if late_request_waiting(r) {
		buf, err := make([]u8, 24, r.arena)
		if err != nil {
			return
		}
		_ = header(r, "Age", strconv.write_int(buf, i64(elapsed) / i64(time.Second), 10))
		return
	}
	text := strconv.write_int(store.age_buf[:], i64(elapsed) / i64(time.Second), 10)
	_ = header(r, "Age", text)
}

// cache_purge drops the answers of the response caches of the app whose path starts with prefix.
// It may be called from any thread; each loop applies the request on its next cache lookup.
cache_purge :: proc(a: ^App($S), prefix: string) {
	mw_purge_app(a, prefix)
}
