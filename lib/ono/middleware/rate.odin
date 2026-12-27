package middleware


import "core:crypto"
import "core:crypto/siphash"
import "core:mem"
import "core:net"
import "core:strconv"
import "core:sync"
import "core:time"
import "onaz:ratelimit"

// Rate limits requests per key across all loops. The default key is the client address,
// IPv6 grouped by /64. Fails: 429 (or on_limit) when the limit is reached, 403 when there is
// no client address and no key, 500 when the arena has no memory for the headers.
Rate :: struct {
	limit:          int, // Requests allowed per window per key. 0 = 100.
	window_seconds: int, // Window in seconds. 0 = 60.
	key:            proc(r: ^Request) -> string, // Request key. Nil uses the client address.
	max_keys:       int, // Keys remembered at once. 0 = 4096; the least recent key is dropped when full.
	on_limit:       proc(r: ^Request) -> Res, // Answer when limited. Nil answers 429.
	no_headers:     bool, // Sends no RateLimit or Retry-After headers when true.
	skip:           Skip, // Skips the limiter when true. Nil never skips.
}

@(private)
RATE_NUMBER_BYTES :: 24

@(private)
RATE_SHARDS :: 16

@(private)
RATE_SHARD_ALIGN :: 128

// Rate_Shard is one part of the table with its own lock, kept on its own cache line.
@(private)
Rate_Shard :: struct {
	lock:    sync.Mutex,
	limiter: ratelimit.Recent_Limiter,
}

@(private)
Rate_Data :: struct {
	shards:     []^Rate_Shard,
	shard_mask: int,
	secret:     [siphash.KEY_SIZE]u8,
	start:      time.Tick,
	key:        proc(r: ^Request) -> string,
	on_limit:   proc(r: ^Request) -> Res,
	skip:       Skip,
	limit:      Static_Header,
	no_headers: bool,
}

// rate_prepare validates the settings and allocates the sharded bounded tables.
rate_prepare :: proc(cfg: Rate, env: ^Prepare_Env) -> Prepared {
	limit := cfg.limit if cfg.limit != 0 else 100
	window := cfg.window_seconds if cfg.window_seconds != 0 else 60
	max_keys := cfg.max_keys if cfg.max_keys != 0 else 4096
	if limit < 1 || window < 1 || max_keys < 1 || max_keys > max(int) / 8 ||
	   i64(window) > max(i64) / 1_000_000_000 {
		return Prepared{problem = "rate settings must be positive and within range"}
	}
	rate, ok := ratelimit.rate_per_period(u64(limit), i64(window) * 1_000_000_000, u64(limit - 1))
	if !ok {
		return Prepared{problem = "invalid rate or window"}
	}
	d, p := prepared_new(env, Rate_Data)
	if d == nil {
		return p
	}
	shard_count := RATE_SHARDS
	if max_keys < shard_count {
		shard_count = 1 // Keep a small table exact instead of making empty shards.
	}
	shards, shard_err := make([]^Rate_Shard, shard_count, env.allocator)
	stride := mem.align_forward_int(size_of(Rate_Shard), RATE_SHARD_ALIGN)
	block, block_err := mem.alloc_bytes(shard_count * stride, RATE_SHARD_ALIGN, env.allocator)
	if shard_err != nil || block_err != nil {
		return Prepared{problem = "out of memory"}
	}
	base, extra := max_keys / shard_count, max_keys % shard_count
	for i in 0 ..< shard_count {
		shard := (^Rate_Shard)(&block[i * stride])
		shard^ = Rate_Shard{}
		capacity := base + 1 if i < extra else base
		if !ratelimit.recent_init(&shard.limiter, rate, capacity, env.allocator) {
			return Prepared{problem = "invalid key capacity or out of memory"}
		}
		shards[i] = shard
	}
	if !cfg.no_headers {
		buf: [24]u8
		value := strconv.write_int(buf[:], i64(limit), 10)
		if d.limit, ok = static_header("RateLimit-Limit", value, env.allocator); !ok {
			return Prepared{problem = "out of memory"}
		}
	}
	crypto.rand_bytes(d.secret[:])
	d.start = time.tick_now()
	d.shards, d.shard_mask = shards, shard_count - 1
	d.key, d.on_limit, d.skip, d.no_headers = cfg.key, cfg.on_limit, cfg.skip, cfg.no_headers
	return p
}

// rate_hash uses a secret hash and groups IPv6 client addresses by their first 64 bits.
@(private)
rate_hash :: proc(d: ^Rate_Data, r: ^Request) -> (u64, bool) {
	if d.key != nil {
		key := d.key(r)
		return siphash.sum_string(key, string(d.secret[:])), true
	}
	addr, ok := client_address(r)
	if !ok {
		return 0, false
	}
	bytes: [17]u8
	switch a in addr {
	case net.IP4_Address:
		bytes[0] = 4
		for b, i in a {
			bytes[1 + i] = b
		}
		return siphash.sum_bytes(bytes[:5], d.secret[:]), true
	case net.IP6_Address:
		bytes[0] = 6
		for i in 0 ..< 4 {
			word := a[i]
			bytes[1 + i * 2] = u8(u16(word) >> 8)
			bytes[2 + i * 2] = u8(u16(word))
		}
		return siphash.sum_bytes(bytes[:9], d.secret[:]), true
	}
	return 0, false
}

// rate_seconds rounds a nonnegative duration up to a whole second.
@(private)
rate_seconds :: proc(ns: i64) -> i64 {
	if ns <= 0 {
		return 0
	}
	return ns / 1_000_000_000 + i64(ns % 1_000_000_000 != 0)
}

// rate_headers writes the prepared limit and per-request decision headers.
@(private)
rate_headers :: proc(r: ^Request, d: ^Rate_Data, dec: ratelimit.Decision) -> bool {
	buf, err := make([]u8, 3 * RATE_NUMBER_BYTES, r.arena)
	if err != nil {
		return false
	}
	remaining := strconv.write_uint(buf[:RATE_NUMBER_BYTES], dec.remaining, 10)
	reset := strconv.write_int(buf[RATE_NUMBER_BYTES:2 * RATE_NUMBER_BYTES], rate_seconds(dec.reset_after_ns), 10)
	if !header_static(r, d.limit) || !header(r, "RateLimit-Remaining", remaining) || !header(r, "RateLimit-Reset", reset) {
		return false
	}
	if !dec.allowed {
		retry := strconv.write_int(buf[2 * RATE_NUMBER_BYTES:], max(rate_seconds(dec.retry_after_ns), 1), 10)
		return header(r, "Retry-After", retry)
	}
	return true
}

// rate_run applies the sharded limiter before the rest of the chain.
rate_run :: #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	d := (^Rate_Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	hash, ok := rate_hash(d, c)
	if !ok {
		return Http_Error{status = 403, message = "Client address unavailable"}
	}
	now := i64(time.tick_since(d.start))
	shard := d.shards[int(hash & u64(d.shard_mask))]
	sync.mutex_lock(&shard.lock)
	dec := ratelimit.recent_allow(&shard.limiter, hash, now)
	sync.mutex_unlock(&shard.lock)
	if !d.no_headers && !rate_headers(c, d, dec) {
		return Http_Error{status = 500, message = "out of memory"}
	}
	if !dec.allowed {
		if d.on_limit != nil {
			return d.on_limit(c)
		}
		return Http_Error{status = 429, message = "Too Many Requests"}
	}
	return next(c)
}
