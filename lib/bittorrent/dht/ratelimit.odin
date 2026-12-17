package dht

// Rate limiting (token buckets, no allocation per packet): one global
// bucket gates outgoing queries; one bucket per source IP gates
// answering incoming queries. Buckets live in a fixed-size array (no
// heap growth at packet rate); overflow evicts round-robin. A zero
// Rate_Config (or a zero Rate_Limiter) means unlimited, which keeps
// node_init behavior unchanged until a caller configures limits.

import "core:net"
import "core:time"

RATE_MAX_SOURCES :: 256

// Rate_Config configures a Rate_Limiter. A per-second rate <= 0 means
// that direction is unlimited. burst <= 0 means burst equals the rate
// (minimum 1 whenever the rate is enabled).
Rate_Config :: struct {
	outgoing_per_sec: int,
	incoming_per_sec: int,
	burst:            int,
}

Rate_Key :: struct {
	is6: bool,
	ip4: net.IP4_Address,
	ip6: net.IP6_Address,
}

Rate_Bucket :: struct {
	key:    Rate_Key,
	tokens: f64,
	last:   time.Tick,
	used:   bool,
}

// Rate_Limiter is a valid zero value (unlimited). Call
// rate_limiter_init to arm configured limits; node_init_with_options
// does this for the node's limiter.
Rate_Limiter :: struct {
	config:    Rate_Config,
	out_tokens: f64,
	out_last:  time.Tick,
	buckets:   [RATE_MAX_SOURCES]Rate_Bucket,
	rr:        int,
	started:   bool,
}

rate_burst_for :: proc(rate: int, burst: int) -> f64 {
	if burst > 0 {
		return f64(burst)
	}
	if rate > 0 {
		return f64(rate)
	}
	return 1
}

// rate_limiter_init arms limiter with config starting full at now.
// False when limiter is nil or already started.
rate_limiter_init :: proc(limiter: ^Rate_Limiter, config: Rate_Config, now: time.Tick) -> bool {
	if limiter == nil || limiter.started {
		return false
	}
	limiter.config = config
	limiter.out_tokens = rate_burst_for(config.outgoing_per_sec, config.burst)
	limiter.out_last = now
	limiter.started = true
	return true
}

rate_refill :: proc(tokens: f64, last: time.Tick, rate: int, burst: int, now: time.Tick) -> (f64, time.Tick) {
	if rate <= 0 {
		return tokens, last
	}
	elapsed := time.tick_diff(last, now)
	if elapsed <= 0 {
		return tokens, last
	}
	cap := rate_burst_for(rate, burst)
	added := f64(i64(elapsed)) / 1e9 * f64(rate)
	next := tokens + added
	if next > cap {
		next = cap
	}
	return next, now
}

// rate_allow_outgoing consumes one global token. True (unlimited)
// when no outgoing rate is configured.
rate_allow_outgoing :: proc(limiter: ^Rate_Limiter, now: time.Tick) -> bool {
	if limiter == nil || limiter.config.outgoing_per_sec <= 0 {
		return true
	}
	limiter.out_tokens, limiter.out_last = rate_refill(limiter.out_tokens, limiter.out_last, limiter.config.outgoing_per_sec, limiter.config.burst, now)
	if limiter.out_tokens >= 1 {
		limiter.out_tokens -= 1
		return true
	}
	return false
}

rate_bucket_for :: proc(limiter: ^Rate_Limiter, key: Rate_Key, now: time.Tick) -> ^Rate_Bucket {
	for i in 0 ..< RATE_MAX_SOURCES {
		if limiter.buckets[i].used && limiter.buckets[i].key == key {
			return &limiter.buckets[i]
		}
	}
	index := -1
	for i in 0 ..< RATE_MAX_SOURCES {
		if !limiter.buckets[i].used {
			index = i
			break
		}
	}
	if index < 0 {
		index = limiter.rr % RATE_MAX_SOURCES
		limiter.rr += 1
	}
	bucket := &limiter.buckets[index]
	bucket.key = key
	bucket.tokens = rate_burst_for(limiter.config.incoming_per_sec, limiter.config.burst)
	bucket.last = now
	bucket.used = true
	return bucket
}

rate_allow_incoming :: proc(limiter: ^Rate_Limiter, key: Rate_Key, now: time.Tick) -> bool {
	if limiter == nil || limiter.config.incoming_per_sec <= 0 {
		return true
	}
	bucket := rate_bucket_for(limiter, key, now)
	bucket.tokens, bucket.last = rate_refill(bucket.tokens, bucket.last, limiter.config.incoming_per_sec, limiter.config.burst, now)
	if bucket.tokens >= 1 {
		bucket.tokens -= 1
		return true
	}
	return false
}

// rate_allow_incoming4 gates answering a query from an IPv4 source.
rate_allow_incoming4 :: proc(limiter: ^Rate_Limiter, ip: net.IP4_Address, now: time.Tick) -> bool {
	return rate_allow_incoming(limiter, Rate_Key{is6 = false, ip4 = ip}, now)
}

// rate_allow_incoming6 gates answering a query from an IPv6 source.
rate_allow_incoming6 :: proc(limiter: ^Rate_Limiter, ip: net.IP6_Address, now: time.Tick) -> bool {
	return rate_allow_incoming(limiter, Rate_Key{is6 = true, ip6 = ip}, now)
}
