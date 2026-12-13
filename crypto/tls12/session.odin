package tls12

import "base:runtime"
import "core:crypto"
import "core:sync"

// Client-side TLS 1.2 session resumption (RFC 5077 session tickets,
// with RFC 5246 session-ID resumption as fallback). A Session_Cache
// holds at most SESSION_CACHE_MAX_ENTRIES sessions keyed by
// (lowercased host name, port); the least recently used entry is
// evicted past the cap. Master secrets (and ticket bytes) are zeroed
// on eviction, replacement, expiry and destroy. The zero Session_Cache
// is valid and initialises lazily on first use. All cache procs lock
// only for the table operation itself, never across I/O.

MAX_SESSION_TICKET :: 4096
SESSION_CACHE_MAX_ENTRIES :: 128

Session_Entry :: struct {
	host:            string,
	port:            int,
	suite:           Cipher_Suite,
	used_ems:        bool,
	master_secret:   [MASTER_SECRET_SIZE]byte,
	session_id:      []byte,
	ticket:          []byte,
	expires_at_unix: i64,
	last_used:       u64,
}

Session_Cache :: struct {
	mu:        sync.Mutex,
	entries:   [dynamic]Session_Entry,
	allocator: runtime.Allocator,
	inited:    bool,
	next_tick: u64,
}

// Session_Candidate is a caller-owned copy of one cache entry,
// borrowed for one handshake attempt. ticket is a fixed-capacity
// inline copy (stored tickets are capped at MAX_SESSION_TICKET), so
// lookup needs no allocation.
Session_Candidate :: struct {
	suite:           Cipher_Suite,
	used_ems:        bool,
	master_secret:   [MASTER_SECRET_SIZE]byte,
	session_id:      [32]byte,
	session_id_len:  int,
	ticket:          [MAX_SESSION_TICKET]byte,
	ticket_len:      int,
	expires_at_unix: i64,
}

session_cache_ensure :: proc(cache: ^Session_Cache, allocator: runtime.Allocator) -> Error {
	if cache.inited {
		return nil
	}
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	made, merr := make([dynamic]Session_Entry, 0, 16, alloc)
	if merr != nil {
		return merr
	}
	cache.entries = made
	cache.allocator = alloc
	cache.inited = true
	return nil
}

session_lower_byte :: proc "contextless" (c: byte) -> byte {
	if c >= 'A' && c <= 'Z' {
		return c + ('a' - 'A')
	}
	return c
}

session_host_equal :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if session_lower_byte(a[i]) != session_lower_byte(b[i]) {
			return false
		}
	}
	return true
}

session_zero_bytes :: proc "contextless" (data: []byte) {
	if len(data) > 0 {
		crypto.zero_explicit(raw_data(data), len(data))
	}
}

session_zero_string :: proc "contextless" (s: string) {
	if len(s) > 0 {
		crypto.zero_explicit(raw_data(transmute([]byte)s), len(s))
	}
}

// session_entry_wipe zeroes the entry's secrets and frees its owned
// slices with alloc. The slot is left as the zero entry.
session_entry_wipe :: proc(entry: ^Session_Entry, alloc: runtime.Allocator) {
	crypto.zero_explicit(&entry.master_secret, size_of(entry.master_secret))
	if len(entry.session_id) > 0 {
		session_zero_bytes(entry.session_id)
		delete(entry.session_id, alloc)
	}
	if len(entry.ticket) > 0 {
		session_zero_bytes(entry.ticket)
		delete(entry.ticket, alloc)
	}
	if len(entry.host) > 0 {
		session_zero_string(entry.host)
		delete(entry.host, alloc)
	}
	entry^ = Session_Entry{}
}

session_cache_find :: proc(cache: ^Session_Cache, host: string, port: int) -> (int, bool) {
	for i in 0 ..< len(cache.entries) {
		entry := &cache.entries[i]
		if entry.port == port && session_host_equal(entry.host, host) {
			return i, true
		}
	}
	return 0, false
}

// session_cache_lookup copies the entry for (host, port) into out and
// marks it recently used. An expired entry is wiped and reported as a
// miss. The lock is held only for the copy.
session_cache_lookup :: proc(
	cache: ^Session_Cache,
	host: string,
	port: int,
	now_unix: i64,
	out: ^Session_Candidate,
) -> bool {
	sync.lock(&cache.mu)
	defer sync.unlock(&cache.mu)
	if !cache.inited {
		return false
	}
	idx, found := session_cache_find(cache, host, port)
	if !found {
		return false
	}
	entry := &cache.entries[idx]
	if entry.expires_at_unix != 0 && now_unix >= entry.expires_at_unix {
		session_entry_wipe(entry, cache.allocator)
		unordered_remove(&cache.entries, idx)
		return false
	}
	if len(entry.ticket) == 0 && len(entry.session_id) == 0 {
		session_entry_wipe(entry, cache.allocator)
		unordered_remove(&cache.entries, idx)
		return false
	}
	cache.next_tick += 1
	entry.last_used = cache.next_tick
	out.suite = entry.suite
	out.used_ems = entry.used_ems
	out.master_secret = entry.master_secret
	out.session_id_len = len(entry.session_id)
	copy(out.session_id[:], entry.session_id)
	out.ticket_len = len(entry.ticket)
	copy(out.ticket[:], entry.ticket)
	out.expires_at_unix = entry.expires_at_unix
	return true
}

session_clone_lower_host :: proc(host: string, alloc: runtime.Allocator) -> (string, Error) {
	buf, berr := make([]byte, len(host), alloc)
	if berr != nil {
		return "", berr
	}
	for i in 0 ..< len(host) {
		buf[i] = session_lower_byte(host[i])
	}
	return transmute(string)buf, nil
}

session_clone_bytes :: proc(data: []byte, alloc: runtime.Allocator) -> ([]byte, Error) {
	if len(data) == 0 {
		return nil, nil
	}
	buf, berr := make([]byte, len(data), alloc)
	if berr != nil {
		return nil, berr
	}
	copy(buf, data)
	return buf, nil
}

// session_cache_store records (or replaces) the session for
// (host, port), cloning host/session_id/ticket with alloc (the cache
// allocator once initialised). expires_at_unix 0 means no known
// expiry. On allocation failure the previous entry (if any) is kept.
@(require_results)
session_cache_store :: proc(
	cache: ^Session_Cache,
	host: string,
	port: int,
	suite: Cipher_Suite,
	used_ems: bool,
	master_secret: []byte,
	session_id: []byte,
	ticket: []byte,
	expires_at_unix: i64,
	allocator: runtime.Allocator,
) -> Error {
	if len(master_secret) != MASTER_SECRET_SIZE {
		return Protocol_Error.Decode_Error
	}
	if len(session_id) > 32 || len(ticket) > MAX_SESSION_TICKET {
		return Protocol_Error.Decode_Error
	}
	sync.lock(&cache.mu)
	defer sync.unlock(&cache.mu)
	ensure_err := session_cache_ensure(cache, allocator)
	if ensure_err != nil {
		return ensure_err
	}
	alloc := cache.allocator
	host_clone, herr := session_clone_lower_host(host, alloc)
	if herr != nil {
		return herr
	}
	sid_clone, serr := session_clone_bytes(session_id, alloc)
	if serr != nil {
		if len(host_clone) > 0 {
			delete(host_clone, alloc)
		}
		return serr
	}
	ticket_clone, terr := session_clone_bytes(ticket, alloc)
	if terr != nil {
		if len(host_clone) > 0 {
			delete(host_clone, alloc)
		}
		if len(sid_clone) > 0 {
			delete(sid_clone, alloc)
		}
		return terr
	}
	entry := Session_Entry{
		host = host_clone,
		port = port,
		suite = suite,
		used_ems = used_ems,
		session_id = sid_clone,
		ticket = ticket_clone,
		expires_at_unix = expires_at_unix,
	}
	copy(entry.master_secret[:], master_secret)
	cache.next_tick += 1
	entry.last_used = cache.next_tick
	if idx, found := session_cache_find(cache, host, port); found {
		session_entry_wipe(&cache.entries[idx], alloc)
		cache.entries[idx] = entry
		return nil
	}
	if len(cache.entries) >= SESSION_CACHE_MAX_ENTRIES {
		evict := 0
		for i in 1 ..< len(cache.entries) {
			if cache.entries[i].last_used < cache.entries[evict].last_used {
				evict = i
			}
		}
		session_entry_wipe(&cache.entries[evict], alloc)
		unordered_remove(&cache.entries, evict)
	}
	if _, aerr := append(&cache.entries, entry); aerr != nil {
		if len(entry.host) > 0 {
			delete(entry.host, alloc)
		}
		if len(entry.session_id) > 0 {
			delete(entry.session_id, alloc)
		}
		if len(entry.ticket) > 0 {
			delete(entry.ticket, alloc)
		}
		crypto.zero_explicit(&entry.master_secret, size_of(entry.master_secret))
		return aerr
	}
	return nil
}

// session_cache_remove wipes and drops the entry for (host, port).
session_cache_remove :: proc(cache: ^Session_Cache, host: string, port: int) {
	if cache == nil {
		return
	}
	sync.lock(&cache.mu)
	defer sync.unlock(&cache.mu)
	if !cache.inited {
		return
	}
	idx, found := session_cache_find(cache, host, port)
	if !found {
		return
	}
	session_entry_wipe(&cache.entries[idx], cache.allocator)
	unordered_remove(&cache.entries, idx)
}

session_cache_count :: proc(cache: ^Session_Cache) -> int {
	if cache == nil {
		return 0
	}
	sync.lock(&cache.mu)
	defer sync.unlock(&cache.mu)
	if !cache.inited {
		return 0
	}
	return len(cache.entries)
}

// session_cache_destroy wipes every master secret and ticket, frees
// all cache storage and resets the cache to its zero value.
session_cache_destroy :: proc(cache: ^Session_Cache) {
	if cache == nil {
		return
	}
	sync.lock(&cache.mu)
	alloc := cache.allocator
	entries := cache.entries
	for i in 0 ..< len(entries) {
		session_entry_wipe(&entries[i], alloc)
	}
	cache.entries = nil
	cache.allocator = runtime.Allocator{}
	cache.inited = false
	cache.next_tick = 0
	sync.unlock(&cache.mu)
	if entries != nil {
		// The dynamic array carries its own allocator (cache.allocator
		// at creation); delete() frees with it.
		delete(entries)
	}
}

// parse_new_session_ticket parses a NewSessionTicket handshake
// message (type 4, RFC 5077 section 3.3): lifetime_hint u32,
// ticket_length u16, ticket bytes, exactly consumed. The returned
// ticket slices into msg.
parse_new_session_ticket :: proc(msg: []byte) -> (ticket: []byte, lifetime_hint: u32, ok: bool) {
	if len(msg) < 4 || msg[0] != HS_NEW_SESSION_TICKET {
		return nil, 0, false
	}
	body_len := (int(msg[1]) << 16) | (int(msg[2]) << 8) | int(msg[3])
	if len(msg) != 4 + body_len || body_len < 6 {
		return nil, 0, false
	}
	body := msg[4:]
	lifetime_hint = (u32(body[0]) << 24) | (u32(body[1]) << 16) | (u32(body[2]) << 8) | u32(body[3])
	ticket_len := (int(body[4]) << 8) | int(body[5])
	if ticket_len == 0 || ticket_len > MAX_SESSION_TICKET || body_len != 6 + ticket_len {
		return nil, 0, false
	}
	return body[6:], lifetime_hint, true
}

// ticket_expiry_unix converts a lifetime hint into an absolute
// expiry; a zero hint means no expiry is known (0).
ticket_expiry_unix :: proc "contextless" (lifetime_hint: u32, now_unix: i64) -> i64 {
	if lifetime_hint == 0 {
		return 0
	}
	return now_unix + i64(lifetime_hint)
}
