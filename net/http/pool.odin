package http

import "base:runtime"
import "core:crypto/tls"
import "core:net"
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

// POOL_PROBE_TIMEOUT bounds the checkout health probe's socket
// window: long enough for a loopback peer close to surface,
// short enough that checkout never blocks on a live peer.
POOL_PROBE_TIMEOUT :: 5 * time.Millisecond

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
			delete(entry.origin, allocator)
		}
		if len(entry.identity) > 0 {
			delete(entry.identity, allocator)
		}
	}
	if entries != nil {
		delete(entries)
	}
	tls12.session_cache_destroy(&pool.tls12_sessions)
}

proxy_identity_of :: proc(proxy: Proxy_Options, allocator: runtime.Allocator) -> (string, Error) {
	if proxy.kind == .None {
		return "", nil
	}
	port := default_proxy_port(proxy.kind, proxy.port)
	b := strings.builder_make(allocator)
	switch proxy.kind {
	case .Http:
		strings.write_string(&b, "http:")
	case .Socks5:
		strings.write_string(&b, "socks5:")
	case .None:
	}
	lower_into_builder(&b, proxy.host)
	strings.write_byte(&b, ':')
	write_u64_to_builder(&b, u64(port))
	strings.write_byte(&b, '|')
	strings.write_string(&b, proxy.username)
	return strings.to_string(b), nil
}

// pool_identity_of builds the canonical pool key for a parsed URL
// plus dial options: origin is "scheme://host:port" (scheme/host
// lowercased, port resolved) and identity is
// origin "|" proxy-identity "|" tls-root-store pointer value.
// Both strings are owned with allocator.
pool_identity_of :: proc(parsed: Parsed_Url, options: Dial_Options, allocator: runtime.Allocator) -> (origin: string, identity: string, err: Error) {
	proxy_id, perr := proxy_identity_of(options.proxy, context.temp_allocator)
	if perr != nil {
		return "", "", perr
	}
	ob := strings.builder_make(allocator)
	lower_into_builder(&ob, parsed.scheme)
	strings.write_string(&ob, "://")
	lower_into_builder(&ob, parsed.host_header)
	strings.write_byte(&ob, ':')
	write_u64_to_builder(&ob, parsed.port)
	origin = strings.to_string(ob)
	ib := strings.builder_make(allocator)
	strings.write_string(&ib, origin)
	strings.write_byte(&ib, '|')
	strings.write_string(&ib, proxy_id)
	strings.write_byte(&ib, '|')
	write_u64_to_builder(&ib, u64(uintptr(cast(rawptr)options.tls_root_store)))
	identity = strings.to_string(ib)
	return origin, identity, nil
}

pool_entry_expired :: proc(entry: Pool_Entry, now: time.Time, idle_timeout: time.Duration) -> bool {
	if idle_timeout < 0 {
		return false
	}
	return time.diff(entry.idle_since, now) > idle_timeout
}

effective_read_timeout :: proc(options: Dial_Options) -> time.Duration {
	if options.read_timeout == 0 {
		return READ_TIMEOUT
	}
	return options.read_timeout
}

// pool_conn_alive is the checkout health check. It never blocks
// beyond POOL_PROBE_TIMEOUT: the socket window is shrunk, one byte
// is probed, and the window is restored. A peer that closed
// answers 0/error immediately; a live peer answers with a timeout
// (no data pending — any actual data is protocol desync and also
// discards the connection). Only reusable, fully drained
// connections with no buffered leftovers qualify. TLS connections
// are probed through their TLS recv, which on the timeout path
// consumes nothing.
pool_conn_alive :: proc(conn: ^Conn, restore_timeout: time.Duration) -> bool {
	if conn == nil || !conn.open || conn.broken || conn.eof || !conn.body_done || !conn.reusable {
		return false
	}
	if conn.rpos < conn.rend {
		return false
	}
	if perr := set_read_timeout(conn, POOL_PROBE_TIMEOUT); perr != nil {
		return false
	}
	alive := pool_probe_once(conn)
	if rerr := set_read_timeout(conn, restore_timeout); rerr != nil {
		return false
	}
	return alive
}

pool_probe_once :: proc(conn: ^Conn) -> bool {
	// Probe into the conn's own receive buffer (consumed prefix):
	// tls.recv may retain the slice, so stack storage is unsafe.
	at := conn.rend
	if at >= len(conn.rbuf) {
		at = 0
	}
	probe := conn.rbuf[at:at + 1]
	switch &s in conn.sock {
	case tls.Socket:
		count, terr := tls.recv(&s, probe)
		if terr != nil {
			if terr == tls.Protocol_Error.Close_Notify {
				return false
			}
			return recv_timeout_err(terr)
		}
		_ = count
		return false
	case tls12.Socket:
		count, terr := tls12.recv(&s, probe)
		if terr != nil {
			if terr == tls12.Protocol_Error.Close_Notify {
				return false
			}
			return tls12_error_is_timeout(terr)
		}
		_ = count
		return false
	case nil:
	}
	count, nerr := net.recv_tcp(conn.tcp, probe)
	if nerr != nil {
		return nerr == .Timeout || nerr == .Would_Block
	}
	_ = count
	return false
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
	return pool_checkout_at(pool, url, options, allocator, time.now())
}

pool_checkout_at :: proc(pool: ^Pool, url: string, options: Dial_Options, allocator: runtime.Allocator, now: time.Time) -> (^Conn, Error) {
	if pool == nil {
		return nil, Http_Error.Bad_State
	}
	parsed, perr := parse_url(url)
	if perr != nil {
		return nil, perr
	}
	pool_alloc := pool_allocator(pool)
	_, identity, ierr := pool_identity_of(parsed, options, context.temp_allocator)
	if ierr != nil {
		return nil, ierr
	}
	restore := effective_read_timeout(options)
	for {
		dead := make([dynamic]^Conn, 0, 4, context.temp_allocator)
		found: Pool_Entry
		have_found := false
		sync.mutex_lock(&pool.mu)
		if pool.closed {
			sync.mutex_unlock(&pool.mu)
			return nil, Http_Error.Closed
		}
		_, _, idle_timeout := pool_caps(pool)
		i := 0
		for i < len(pool.entries) {
			entry := pool.entries[i]
			if pool_entry_expired(entry, now, idle_timeout) {
				append(&dead, entry.conn)
				delete(entry.origin, pool_alloc)
				delete(entry.identity, pool_alloc)
				unordered_remove(&pool.entries, i)
				continue
			}
			i += 1
		}
		for idx := len(pool.entries) - 1; idx >= 0; idx -= 1 {
			if pool.entries[idx].identity == identity {
				found = pool.entries[idx]
				have_found = true
				unordered_remove(&pool.entries, idx)
				break
			}
		}
		sync.mutex_unlock(&pool.mu)
		for stale in dead {
			free_pool_conn(stale)
		}
		if have_found {
			delete(found.origin, pool_alloc)
			if pool_conn_alive(found.conn, restore) {
				// The conn takes ownership of a copy of the
				// identity under its own allocator.
				identity_owned, cerr := strings.clone(found.identity, found.conn.allocator)
				delete(found.identity, pool_alloc)
				if cerr != nil {
					free_pool_conn(found.conn)
					return nil, cerr
				}
				if len(found.conn.pool_identity) > 0 {
					delete(found.conn.pool_identity, found.conn.allocator)
				}
				found.conn.pool_identity = identity_owned
				return found.conn, nil
			}
			delete(found.identity, pool_alloc)
			free_pool_conn(found.conn)
			continue
		}
		break
	}
	conn, merr := new(Conn, allocator)
	if merr != nil {
		return nil, merr
	}
	dial_options := options
	if dial_options.tls12_session_cache == nil {
		dial_options.tls12_session_cache = &pool.tls12_sessions
	}
	if derr := dial_with_options(conn, url, dial_options, allocator); derr != nil {
		free(conn, allocator)
		return nil, derr
	}
	identity_owned, ierr2 := strings.clone(identity, allocator)
	if ierr2 != nil {
		close(conn)
		free(conn, allocator)
		return nil, ierr2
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
			delete(origin_owned, pool_alloc)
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
	dead := make([dynamic]^Conn, 0, 4, context.temp_allocator)
	store := false
	sync.mutex_lock(&pool.mu)
	if !pool.closed {
		i := 0
		for i < len(pool.entries) {
			entry := pool.entries[i]
			if pool_entry_expired(entry, now, idle_timeout) {
				append(&dead, entry.conn)
				delete(entry.origin, pool_alloc)
				delete(entry.identity, pool_alloc)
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
		delete(origin_str, pool_alloc)
		delete(identity_str, pool_alloc)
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

// pool_request performs one request through the pool: checkout (or
// dial), attach Authorization/Cookie per augment rules, store
// response Set-Cookie headers, read the whole body bounded by
// max_body_bytes, then check the connection back in (closed when
// not reusable). Response and body are owned like
// fetch_with_redirects results.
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
			delete(added_auth, allocator)
		}
		if len(added_cookie) > 0 {
			delete(added_cookie, allocator)
		}
		if len(added_auth) > 0 || len(added_cookie) > 0 {
			delete(send_headers, allocator)
		}
	}
	conn, cerr := pool_checkout(pool, req.url, options.dial, allocator)
	if cerr != nil {
		return {}, nil, cerr
	}
	defer pool_checkin(pool, conn)
	sendeq := Request{
		method                 = req.method,
		url                    = req.url,
		headers                = send_headers,
		range                  = req.range,
		body                   = req.body,
		decode_content_encoding = req.decode_content_encoding,
		max_decoded_bytes      = req.max_decoded_bytes,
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
	effective_decode := req.decode_content_encoding
	if _, has_range := req.range.(Byte_Range); has_range {
		effective_decode = false
	}
	final_body, berr := read_final_body(conn, response, cap_body, effective_decode, allocator)
	if berr != nil {
		free_response(response, allocator)
		return {}, nil, berr
	}
	return response, final_body, nil
}
