// Shared settings and counters for Redis clients used by ono middleware.
package redis_store

import "core:sync"
import redis "onaz:db/redis"
import "onaz:net/loop"

// Failure tells middleware what to do when a Redis command does not answer.
Failure :: enum u8 {
	Refuse,
	Go_On,
}

// Store holds settings shared by every loop client. It is owned by the caller
// and must stay at a stable address and not be copied after first use.
// Memory: owned by the caller for the life of its clients. Thread: settings are
// read on client loop threads; the counters update atomically.
Store :: struct {
	options:              redis.Connect_Options, // Host, port, login, db and RESP version.
	prefix:               string, // Put before every key. Empty means "ono:".
	connections_per_loop: int,    // Connections of one loop client. Zero means 1, at most 64.
	timeout_ms:           int,    // Limit for one command, in milliseconds. Zero means 1000.
	max_waiting:          int,    // Commands of one loop that may wait. Zero means 4096.
	on_failure:           Failure, // Read by middleware when Redis does not answer.
	// Counters for stats(). Leave them alone after first use: the package
	// updates them from loop threads, and users must not write them.
	stat_commands:        u64,
	stat_failures:        u64,
	stat_timeouts:        u64,
	stat_reconnects:      u64,
}

// Stats is a point-in-time copy of the store counters.
Stats :: struct {
	commands, failures, timeouts, reconnects: u64,
}

// stats reads the counters of s. A nil store reads zero counters.
// Thread: any thread. Memory: the result is a copy, owned by the caller.
stats :: proc(s: ^Store) -> Stats {
	if s == nil {
		return {}
	}
	return Stats{
		commands   = sync.atomic_load_explicit(&s.stat_commands, .Relaxed),
		failures   = sync.atomic_load_explicit(&s.stat_failures, .Relaxed),
		timeouts   = sync.atomic_load_explicit(&s.stat_timeouts, .Relaxed),
		reconnects = sync.atomic_load_explicit(&s.stat_reconnects, .Relaxed),
	}
}

// stat_add adds one to a store counter from any loop thread.
@(private)
stat_add :: proc(p: ^u64) {
	_ = sync.atomic_add_explicit(p, 1, .Relaxed)
}

// effective_prefix returns the key prefix, with the default applied.
@(private)
effective_prefix :: proc(s: ^Store) -> string {
	if s == nil || len(s.prefix) == 0 {
		return "ono:"
	}
	return s.prefix
}

// effective_timeout_ms returns one command limit in milliseconds.
@(private)
effective_timeout_ms :: proc(s: ^Store) -> i64 {
	if s == nil || s.timeout_ms <= 0 {
		return 1000
	}
	return min(i64(s.timeout_ms), i64(loop.MAX_TIMER_MS))
}

// effective_max_waiting returns how many commands one loop may have waiting.
@(private)
effective_max_waiting :: proc(s: ^Store) -> int {
	if s == nil || s.max_waiting <= 0 {
		return 4096
	}
	return s.max_waiting
}

// effective_connections returns the number of connections for one loop.
@(private)
effective_connections :: proc(s: ^Store) -> int {
	if s == nil || s.connections_per_loop <= 0 {
		return 1
	}
	return min(s.connections_per_loop, 64)
}

