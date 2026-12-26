package http

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:time"
import "onaz:crypto/tls12"

// A bounded, thread-safe pool of idle keep-alive connections keyed
// by (scheme, host, port, proxy identity, TLS root store identity).
// One short-held mutex guards the idle list; it is never held
// across dial, send, read or the checkout health probe. Checkout
// hands the caller sole ownership of the Conn: return it with
// pool_checkin (which stores it when reusable and under the caps,
// and closes it otherwise) or close and free it yourself
// (close(conn); free(conn, conn.allocator)).

DEFAULT_POOL_MAX_IDLE_TOTAL :: 32
DEFAULT_POOL_MAX_IDLE_PER_ORIGIN :: 4
DEFAULT_POOL_IDLE_TIMEOUT :: 90 * time.Second

// POOL_PROBE_TIMEOUT is retained for source compatibility. Checkout
// no longer waits on a socket timeout; the OS-specific pool_probe
// files do a non-blocking raw-socket peek instead.
POOL_PROBE_TIMEOUT :: 5 * time.Millisecond

// pool_probe_result is the checkout health probe verdict: Alive
// means no bytes are pending and the peer has not closed; Closed
// means the peer closed or the peek failed; Data means bytes are
// already queued (protocol desync or a TLS close_notify/frame), so
// the connection must not be reused.
pool_probe_result :: enum {
	Alive,
	Closed,
	Data,
}

// Pool_Options bounds idle storage. Zero/negative caps use the
// DEFAULT_POOL_* values; idle_timeout 0 uses
// DEFAULT_POOL_IDLE_TIMEOUT and a negative value never expires
// idle connections.
Pool_Options :: struct {
	max_idle_total:      int,
	max_idle_per_origin: int,
	idle_timeout:        time.Duration,
}

Pool_Entry :: struct {
	origin:     string,
	identity:   string,
	conn:       ^Conn,
	idle_since: time.Time,
}

// Pool is an idle-connection pool. The zero value is a valid pool
// with default options and context.allocator; init_pool sets
// explicit options/allocator. A Pool must not be copied after use
// (it owns a mutex).
Pool :: struct {
	mu:        sync.Mutex,
	entries:   [dynamic]Pool_Entry,
	options:   Pool_Options,
	allocator: runtime.Allocator,
	closed:    bool,
	// tls12_sessions is the pool-owned TLS 1.2 session cache used
	// by fresh dials that did not name a Dial_Options cache.
	// Destroyed by pool_close; zero value is valid.
	tls12_sessions: tls12.Session_Cache,
}

init_pool :: proc(pool: ^Pool, options: Pool_Options, allocator := context.allocator) {
	if pool == nil {
		return
	}
	pool.options = options
	pool.allocator = allocator
	if pool.entries == nil {
		pool.entries = make([dynamic]Pool_Entry, 0, 8, allocator)
	}
}

pool_allocator :: proc(pool: ^Pool) -> runtime.Allocator {
	if pool != nil && pool.allocator.procedure != nil {
		return pool.allocator
	}
	return context.allocator
}

pool_caps :: proc(pool: ^Pool) -> (total: int, per_origin: int, idle_timeout: time.Duration) {
	total = pool.options.max_idle_total
	if total <= 0 {
		total = DEFAULT_POOL_MAX_IDLE_TOTAL
	}
	per_origin = pool.options.max_idle_per_origin
	if per_origin <= 0 {
		per_origin = DEFAULT_POOL_MAX_IDLE_PER_ORIGIN
	}
	idle_timeout = pool.options.idle_timeout
	if idle_timeout == 0 {
		idle_timeout = DEFAULT_POOL_IDLE_TIMEOUT
	}
	return total, per_origin, idle_timeout
}

// pool_close closes every idle connection, releases pool storage
// and marks the pool closed (later checkins just close). Checked
// out connections are the caller's responsibility.
pool_close :: proc(pool: ^Pool) {
	if pool == nil {
		return
	}
	allocator := pool_allocator(pool)
	sync.mutex_lock(&pool.mu)
	pool.closed = true
	entries := pool.entries
	pool.entries = nil
	sync.mutex_unlock(&pool.mu)
	for entry in entries {
		free_pool_conn(entry.conn)
		if len(entry.origin) > 0 {
			runtime.delete(entry.origin, allocator)
		}
		if len(entry.identity) > 0 {
			runtime.delete(entry.identity, allocator)
		}
	}
	if entries != nil {
		runtime.delete(entries)
	}
	tls12.session_cache_destroy(&pool.tls12_sessions)
}

// pool_close_idle closes every idle connection and returns how many; the pool
// stays open and usable, and checked-out connections are not touched.
pool_close_idle :: proc(pool: ^Pool) -> int {
	if pool == nil { return 0 }
	allocator := pool_allocator(pool)
	closed := 0
	batch: [16]Pool_Entry
	for {
		count := 0
		sync.mutex_lock(&pool.mu)
		for count < len(batch) && len(pool.entries) > 0 {
			batch[count] = pop(&pool.entries)
			count += 1
		}
		sync.mutex_unlock(&pool.mu)
		if count == 0 { return closed }
		for i in 0 ..< count {
			entry := batch[i]
			free_pool_conn(entry.conn)
			if len(entry.origin) > 0 { runtime.delete(entry.origin, allocator) }
			if len(entry.identity) > 0 { runtime.delete(entry.identity, allocator) }
			closed += 1
		}
	}
}

pool_len_add :: proc "contextless" (total: ^u64, amount: int) -> bool {
	if amount < 0 || u64(amount) > max(u64) - total^ {
		return false
	}
	total^ += u64(amount)
	return true
}

write_proxy_identity :: proc(b: ^strings.Builder, proxy: Proxy_Options) {
	if proxy.kind == .None {
		return
	}
	port := default_proxy_port(proxy.kind, proxy.port)
	switch proxy.kind {
	case .Http:
		strings.write_string(b, "http:")
	case .Socks5:
		strings.write_string(b, "socks5:")
	case .None:
	}
	lower_into_builder(b, proxy.host)
	strings.write_byte(b, ':')
	write_u64_to_builder(b, u64(port))
	strings.write_byte(b, '|')
	strings.write_string(b, proxy.username)
}

proxy_identity_of :: proc(proxy: Proxy_Options, allocator: runtime.Allocator) -> (string, Error) {
	if proxy.kind == .None {
		return "", nil
	}
	b := strings.builder_make(allocator)
	write_proxy_identity(&b, proxy)
	return strings.to_string(b), nil
}

write_pool_origin :: proc(b: ^strings.Builder, parsed: Parsed_Url) {
	lower_into_builder(b, parsed.scheme)
	strings.write_string(b, "://")
	lower_into_builder(b, parsed.host_header)
	strings.write_byte(b, ':')
	write_u64_to_builder(b, parsed.port)
}

write_pool_identity_from_parsed :: proc(b: ^strings.Builder, parsed: Parsed_Url, options: Dial_Options) {
	write_pool_origin(b, parsed)
	strings.write_byte(b, '|')
	write_proxy_identity(b, options.proxy)
	strings.write_byte(b, '|')
	write_u64_to_builder(b, u64(uintptr(cast(rawptr)options.tls_root_store)))
}

proxy_identity_length :: proc(proxy: Proxy_Options) -> (length: int, ok: bool) {
	if proxy.kind == .None {
		return 0, true
	}
	total: u64 = 0
	switch proxy.kind {
	case .Http:
		if !pool_len_add(&total, len("http:")) {
			return 0, false
		}
	case .Socks5:
		if !pool_len_add(&total, len("socks5:")) {
			return 0, false
		}
	case .None:
	}
	if !pool_len_add(&total, len(proxy.host)) || !pool_len_add(&total, 1) {
		return 0, false
	}
	port := default_proxy_port(proxy.kind, proxy.port)
	if port < 0 || !pool_len_add(&total, u64_decimal_digits(u64(port))) {
		return 0, false
	}
	if !pool_len_add(&total, 1) || !pool_len_add(&total, len(proxy.username)) {
		return 0, false
	}
	if total > u64(max(int)) {
		return 0, false
	}
	return int(total), true
}

pool_identity_length :: proc(parsed: Parsed_Url, options: Dial_Options) -> (length: int, ok: bool) {
	total: u64 = 0
	if !pool_len_add(&total, len(parsed.scheme)) || !pool_len_add(&total, len("://")) {
		return 0, false
	}
	if !pool_len_add(&total, len(parsed.host_header)) || !pool_len_add(&total, 1) {
		return 0, false
	}
	if !pool_len_add(&total, u64_decimal_digits(parsed.port)) {
		return 0, false
	}
	proxy_len, proxy_ok := proxy_identity_length(options.proxy)
	if !proxy_ok || !pool_len_add(&total, 1) || !pool_len_add(&total, proxy_len) {
		return 0, false
	}
	if !pool_len_add(&total, 1) || !pool_len_add(&total, u64_decimal_digits(u64(uintptr(cast(rawptr)options.tls_root_store)))) {
		return 0, false
	}
	if total > u64(max(int)) {
		return 0, false
	}
	return int(total), true
}

// pool_identity_of builds the canonical pool key for a parsed URL
// plus dial options: origin is "scheme://host:port" (scheme/host
// lowercased, port resolved) and identity is
// origin "|" proxy-identity "|" tls-root-store pointer value.
// Both strings are owned with allocator.
pool_identity_of :: proc(parsed: Parsed_Url, options: Dial_Options, allocator: runtime.Allocator) -> (origin: string, identity: string, err: Error) {
	ob := strings.builder_make(allocator)
	write_pool_origin(&ob, parsed)
	origin = strings.to_string(ob)
	ib := strings.builder_make(allocator)
	write_pool_identity_from_parsed(&ib, parsed, options)
	identity = strings.to_string(ib)
	return origin, identity, nil
}

pool_entry_expired :: proc(entry: Pool_Entry, now: time.Time, idle_timeout: time.Duration) -> bool {
	if idle_timeout < 0 {
		return false
	}
	return time.diff(entry.idle_since, now) > idle_timeout
}

// pool_conn_alive is the checkout health check. It never waits: a
// non-blocking raw TCP peek (MSG_PEEK|MSG_DONTWAIT, or poll/WSAPoll
// with zero timeout) distinguishes a live idle connection (would
// block, so alive) from a peer close (0/error, so closed) and from
// queued bytes (protocol desync, or a TLS close_notify/frame, so
// discard). TLS connections peek their underlying raw socket, so a
// pending close_notify is any pending byte and discards the
// connection without decrypting. Only reusable, fully drained
// connections with no buffered leftovers qualify.
pool_conn_alive :: proc(conn: ^Conn) -> bool {
	if conn == nil || !conn.open || conn.broken || conn.eof || !conn.body_done || !conn.reusable {
		return false
	}
	if conn.rpos < conn.rend {
		return false
	}
	return pool_probe_tcp(conn.tcp) == .Alive
}

free_pool_conn :: proc(conn: ^Conn) {
	if conn == nil {
		return
	}
	allocator := conn.allocator
	close(conn)
	free(conn, allocator)
}

// pool_checkout returns a live connection for url: an idle pooled
// connection for the same (scheme, host, port, proxy, TLS roots)
// identity that passes the health probe and idle-timeout pruning,
// or a freshly dialed one (options applied, outside the lock).
// Expired and dead idle connections are closed and dropped. The
// caller owns the result and must pool_checkin it or close+free
// it (close(conn); free(conn, conn.allocator)).
@(require_results)
pool_checkout :: proc(pool: ^Pool, url: string, options: Dial_Options, allocator := context.allocator) -> (^Conn, Error) {
	conn, _, err := pool_checkout_ex(pool, url, options, allocator, true)
	return conn, err
}

// pool_checkout_ex is the shared checkout. allow_reuse false skips
// idle lookup and dials a fresh connection (used for the one retry
// after a stale pooled connection fails before any response byte).
@(require_results)
pool_checkout_ex :: proc(pool: ^Pool, url: string, options: Dial_Options, allocator: runtime.Allocator, allow_reuse: bool) -> (conn: ^Conn, reused: bool, err: Error) {
	if pool == nil {
		return nil, false, Http_Error.Bad_State
	}
	parsed, perr := parse_url(url)
	if perr != nil {
		return nil, false, perr
	}
	pool_alloc := pool_allocator(pool)
	identity_len, identity_len_ok := pool_identity_length(parsed, options)
	if !identity_len_ok {
		return nil, false, runtime.Allocator_Error.Out_Of_Memory
	}
	identity_heap: string
	defer if len(identity_heap) > 0 {
		runtime.delete(identity_heap, allocator)
	}
	identity_stack: [512]u8
	identity: string
	if identity_len <= len(identity_stack) {
		ib := strings.builder_from_bytes(identity_stack[:identity_len])
		write_pool_identity_from_parsed(&ib, parsed, options)
		identity = strings.to_string(ib)
	} else {
		ib := strings.builder_make(allocator)
		write_pool_identity_from_parsed(&ib, parsed, options)
		identity = strings.to_string(ib)
		identity_heap = identity
	}
	now := time.now()
	for {
		dead := make([dynamic]^Conn, 0, allocator)
		found: Pool_Entry
		have_found := false
		sync.mutex_lock(&pool.mu)
		if pool.closed {
			sync.mutex_unlock(&pool.mu)
			return nil, false, Http_Error.Closed
		}
		_, _, idle_timeout := pool_caps(pool)
		i := 0
		for i < len(pool.entries) {
			entry := pool.entries[i]
			if pool_entry_expired(entry, now, idle_timeout) {
				if _, aerr := append(&dead, entry.conn); aerr != nil {
					free_pool_conn(entry.conn)
				}
				runtime.delete(entry.origin, pool_alloc)
				runtime.delete(entry.identity, pool_alloc)
				unordered_remove(&pool.entries, i)
				continue
			}
			i += 1
		}
		if allow_reuse {
			for idx := len(pool.entries) - 1; idx >= 0; idx -= 1 {
				if pool.entries[idx].identity == identity {
					found = pool.entries[idx]
					have_found = true
					unordered_remove(&pool.entries, idx)
					break
				}
			}
		}
		sync.mutex_unlock(&pool.mu)
		for stale in dead {
			free_pool_conn(stale)
		}
		if dead != nil {
			runtime.delete(dead)
		}
		if have_found {
			runtime.delete(found.origin, pool_alloc)
			if pool_conn_alive(found.conn) {
				// The conn takes ownership of a copy of the
				// identity under its own allocator.
				identity_owned, cerr := strings.clone(found.identity, found.conn.allocator)
				runtime.delete(found.identity, pool_alloc)
				if cerr != nil {
					free_pool_conn(found.conn)
					return nil, false, cerr
				}
				if len(found.conn.pool_identity) > 0 {
					runtime.delete(found.conn.pool_identity, found.conn.allocator)
				}
				found.conn.pool_identity = identity_owned
				return found.conn, true, nil
			}
			runtime.delete(found.identity, pool_alloc)
			free_pool_conn(found.conn)
			continue
		}
		break
	}
	fresh, derr := pool_dial_new(pool, url, options, identity, allocator)
	if derr != nil {
		return nil, false, derr
	}
	return fresh, false, nil
}

@(require_results)
pool_dial_new :: proc(pool: ^Pool, url: string, options: Dial_Options, identity: string, allocator: runtime.Allocator) -> (conn: ^Conn, err: Error) {
	new_conn, merr := new(Conn, allocator)
	if merr != nil {
		return nil, merr
	}
	conn = new_conn
	dial_options := options
	if dial_options.tls12_session_cache == nil {
		dial_options.tls12_session_cache = &pool.tls12_sessions
	}
	if derr := dial_with_options(conn, url, dial_options, allocator); derr != nil {
		free(conn, allocator)
		return nil, derr
	}
	identity_owned, ierr := strings.clone(identity, allocator)
	if ierr != nil {
		close(conn)
		free(conn, allocator)
		return nil, ierr
	}
	conn.pool_identity = identity_owned
	return conn, nil
}

// pool_checkin consumes conn: it is stored idle when reusable(),
// the pool is open and total/per-origin idle caps allow; otherwise
// it is closed and freed. The key is conn's pool identity set at
// checkout; a directly dialed conn (no identity) derives an
// origin-only identity from conn.origin. Never check in twice.
pool_checkin :: proc(pool: ^Pool, conn: ^Conn) {
	if conn == nil {
		return
	}
	if pool == nil {
		free_pool_conn(conn)
		return
	}
	pool_alloc := pool_allocator(pool)
	if !reusable(conn) {
		free_pool_conn(conn)
		return
	}
	origin_str := ""
	identity_str := ""
	if len(conn.pool_identity) > 0 {
		sep := strings.index_byte(conn.pool_identity, '|')
		if sep >= 0 {
			origin_str = conn.pool_identity[:sep]
		} else {
			origin_str = conn.pool_identity
		}
		origin_owned, oerr := strings.clone(origin_str, pool_alloc)
		if oerr != nil {
			free_pool_conn(conn)
			return
		}
		identity_owned, ierr := strings.clone(conn.pool_identity, pool_alloc)
		if ierr != nil {
			runtime.delete(origin_owned, pool_alloc)
			free_pool_conn(conn)
			return
		}
		pool_checkin_entry(pool, conn, origin_owned, identity_owned, pool_alloc)
		return
	}
	parsed, perr := parse_url(conn.origin)
	if perr != nil {
		free_pool_conn(conn)
		return
	}
	o2, id2, ierr2 := pool_identity_of(parsed, {}, pool_alloc)
	if ierr2 != nil {
		free_pool_conn(conn)
		return
	}
	origin_str = o2
	identity_str = id2
	pool_checkin_entry(pool, conn, origin_str, identity_str, pool_alloc)
}

// pool_checkin_entry takes ownership of origin_str/identity_str
// (pool allocator) and of conn: it stores all three under the
// lock when caps allow, else frees the strings and closes conn
// after unlocking.
pool_checkin_entry :: proc(pool: ^Pool, conn: ^Conn, origin_str: string, identity_str: string, pool_alloc: runtime.Allocator) {
	now := time.now()
	max_total, max_per_origin, idle_timeout := pool_caps(pool)
	dead := make([dynamic]^Conn, 0, pool_alloc)
	defer if dead != nil {
		runtime.delete(dead)
	}
	store := false
	sync.mutex_lock(&pool.mu)
	if !pool.closed {
		i := 0
		for i < len(pool.entries) {
			entry := pool.entries[i]
			if pool_entry_expired(entry, now, idle_timeout) {
				if _, aerr := append(&dead, entry.conn); aerr != nil {
					free_pool_conn(entry.conn)
				}
				runtime.delete(entry.origin, pool_alloc)
				runtime.delete(entry.identity, pool_alloc)
				unordered_remove(&pool.entries, i)
				continue
			}
			i += 1
		}
		origin_count := 0
		for entry in pool.entries {
			if entry.origin == origin_str {
				origin_count += 1
			}
		}
		if len(pool.entries) < max_total && origin_count < max_per_origin {
			if _, aerr := append(&pool.entries, Pool_Entry{origin = origin_str, identity = identity_str, conn = conn, idle_since = now}); aerr == nil {
				store = true
			}
		}
	}
	sync.mutex_unlock(&pool.mu)
	for stale in dead {
		free_pool_conn(stale)
	}
	if !store {
		runtime.delete(origin_str, pool_alloc)
		runtime.delete(identity_str, pool_alloc)
		free_pool_conn(conn)
	}
}

// pool_idle_count returns the number of idle connections currently
// stored (expired ones are pruned at checkout/checkin).
pool_idle_count :: proc(pool: ^Pool) -> int {
	if pool == nil {
		return 0
	}
	sync.mutex_lock(&pool.mu)
	defer sync.mutex_unlock(&pool.mu)
	return len(pool.entries)
}

// Pool_Request_Options tunes pool_request. max_body_bytes 0 uses
// DEFAULT_MAX_REDIRECT_BODY_BYTES. cookies nil disables cookie
// sending and storing; now_unix 0 means the current time.
Pool_Request_Options :: struct {
	dial:           Dial_Options,
	cookies:        ^Cookie_Jar,
	now_unix:       i64,
	max_body_bytes: int,
	basic_auth:     Basic_Credentials,
}

@(require_results)
pool_exchange_once :: proc(conn: ^Conn, req: Request, send_headers: []Header, options: Pool_Request_Options, cap_body: int, effective_decode: bool, now_unix: i64, allocator: runtime.Allocator) -> (Response, []u8, Error) {
	sendeq := Request{
		method                  = req.method,
		url                     = req.url,
		headers                 = send_headers,
		range                   = req.range,
		body                    = req.body,
		decode_content_encoding = req.decode_content_encoding,
		max_decoded_bytes       = req.max_decoded_bytes,
	}
	if serr := send(conn, sendeq); serr != nil {
		return {}, nil, serr
	}
	response, rerr := read_head(conn, allocator)
	if rerr != nil {
		return {}, nil, rerr
	}
	if options.cookies != nil {
		if serr := cookie_jar_store_response(options.cookies, response.headers, req.url, now_unix); serr != nil {
			free_response(response, allocator)
			return {}, nil, serr
		}
	}
	final_body, berr := read_final_body(conn, response, cap_body, effective_decode, allocator)
	if berr != nil {
		free_response(response, allocator)
		return {}, nil, berr
	}
	return response, final_body, nil
}

// pool_request performs one request through the pool: checkout (or
// dial), attach Authorization/Cookie per augment rules, store
// response Set-Cookie headers, read the whole body bounded by
// max_body_bytes, then check the connection back in (closed when
// not reusable). A reused pooled connection that fails before any
// response byte is retried once on a fresh connection when the
// request is idempotent. Response and body are owned like request
// results.
@(require_results)
pool_request :: proc(pool: ^Pool, req: Request, options: Pool_Request_Options, allocator := context.allocator) -> (resp: Response, body: []u8, err: Error) {
	if pool == nil {
		return {}, nil, Http_Error.Bad_State
	}
	if _, perr := parse_url(req.url); perr != nil {
		return {}, nil, perr
	}
	now_unix := options.now_unix
	if now_unix == 0 {
		now_unix = time.time_to_unix(time.now())
	}
	cap_body := options.max_body_bytes
	if cap_body <= 0 {
		cap_body = DEFAULT_MAX_REDIRECT_BODY_BYTES
	}
	send_headers, added_auth, added_cookie, aerr := augment_request_headers(req.headers, req.url, options.basic_auth, options.cookies, now_unix, allocator)
	if aerr != nil {
		return {}, nil, aerr
	}
	defer {
		if len(added_auth) > 0 {
			runtime.delete(added_auth, allocator)
		}
		if len(added_cookie) > 0 {
			runtime.delete(added_cookie, allocator)
		}
		if len(added_auth) > 0 || len(added_cookie) > 0 {
			runtime.delete(send_headers, allocator)
		}
	}
	effective_decode := req.decode_content_encoding
	if _, has_range := req.range.(Byte_Range); has_range {
		effective_decode = false
	}
	retried := false
	for {
		conn, reused, cerr := pool_checkout_ex(pool, req.url, options.dial, allocator, !retried)
		if cerr != nil {
			return {}, nil, cerr
		}
		response, final_body, xerr := pool_exchange_once(conn, req, send_headers, options, cap_body, effective_decode, now_unix, allocator)
		if xerr == nil {
			pool_checkin(pool, conn)
			return response, final_body, nil
		}
		if !retried && reused && request_can_retry(req.method, req.body) &&
		   retryable_transport_error(xerr) && !conn.received_input {
			retried = true
			pool_checkin(pool, conn)
			continue
		}
		pool_checkin(pool, conn)
		return {}, nil, xerr
	}
}
