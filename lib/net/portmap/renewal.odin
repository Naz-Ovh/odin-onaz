package portmap

// Lease-renewal scheduler: pure and caller-driven. It owns no
// threads, never sleeps and reads no clock; the caller passes the
// current time to every proc and acts on the events renewal_poll
// returns. A tracked mapping comes due at half its granted lease
// plus jitter (uniform within +/-%RENEWAL_JITTER_PERCENT of
// the half, drawn from a small xorshift64* seeded at init), failed
// renewals retry with doubling backoff capped at
// RENEWAL_BACKOFF_MAX, and a mapping whose granted lease expires
// before any renewal succeeds is reported Lost exactly once.
// External-address changes seen on a successful renewal are queued
// as External_Changed events for the next poll.

import "core:net"
import "core:time"

RENEWAL_JITTER_PERCENT :: 10
RENEWAL_BACKOFF_BASE :: 1 * time.Second
RENEWAL_BACKOFF_MAX :: 60 * time.Second

Renewal_Event_Kind :: enum {
	Renew_Due,
	Lost,
	External_Changed,
}

Renewal_Event :: struct {
	kind:          Renewal_Event_Kind,
	id:            u64,
	transport:     Transport,
	internal_port: u16,
	old_external:  net.Endpoint,
	new_external:  net.Endpoint,
	attempts:      u32,
	at:            time.Time,
}

Renewal_Entry :: struct {
	id:            u64,
	transport:     Transport,
	internal_port: u16,
	external:      net.Endpoint,
	granted_at:    time.Time,
	expires_at:    time.Time,
	next_at:       time.Time,
	attempts:      u32,
	retry_pending: bool,
	due_reported:  bool,
	lost:          bool,
}

Renewal_Scheduler :: struct {
	entries: [dynamic]Renewal_Entry,
	pending: [dynamic]Renewal_Event,
	state:   u64,
}

// renewal_init prepares sched (its zero value is also usable, with
// the context allocator and a fixed default seed). seed feeds the
// jitter generator; equal seeds and equal call sequences give equal
// renew times, which is what makes the schedule testable.
renewal_init :: proc(sched: ^Renewal_Scheduler, allocator := context.allocator, seed: u64 = 0) {
	if sched == nil {
		return
	}
	if sched.entries == nil {
		sched.entries = make([dynamic]Renewal_Entry, 0, 4, allocator)
	}
	if sched.pending == nil {
		sched.pending = make([dynamic]Renewal_Event, 0, 4, allocator)
	}
	sched.state = seed
}

renewal_destroy :: proc(sched: ^Renewal_Scheduler) {
	if sched == nil {
		return
	}
	if sched.entries != nil {
		delete(sched.entries)
	}
	if sched.pending != nil {
		delete(sched.pending)
	}
	sched^ = Renewal_Scheduler{}
}

renewal_next_random :: proc(sched: ^Renewal_Scheduler) -> u64 {
	x := sched.state
	if x == 0 {
		x = 0x9E3779B97F4A7C15
	}
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	sched.state = x
	return x * 0x2545F4914F6CDD1D
}

// renewal_half_with_jitter returns half the lease offset by a uniform
// jitter within +/-%RENEWAL_JITTER_PERCENT of that half.
renewal_half_with_jitter :: proc(sched: ^Renewal_Scheduler, lease_seconds: u32) -> time.Duration {
	total_ns := i64(lease_seconds) * i64(time.Second)
	half_ns := total_ns / 2
	range_ns := half_ns * i64(RENEWAL_JITTER_PERCENT) / 100
	roll := i64(renewal_next_random(sched) % 2001) - 1000
	offset_ns := range_ns * roll / 1000
	return time.Duration(half_ns + offset_ns)
}

renewal_backoff_delay :: proc "contextless" (attempts: u32) -> time.Duration {
	delay := RENEWAL_BACKOFF_BASE
	for i: u32 = 1; i < attempts; i += 1 {
		delay *= 2
		if delay >= RENEWAL_BACKOFF_MAX {
			return RENEWAL_BACKOFF_MAX
		}
	}
	if delay > RENEWAL_BACKOFF_MAX {
		return RENEWAL_BACKOFF_MAX
	}
	return delay
}

renewal_find_index :: proc(sched: ^Renewal_Scheduler, id: u64) -> (int, bool) {
	if sched == nil {
		return 0, false
	}
	for i in 0 ..< len(sched.entries) {
		if sched.entries[i].id == id {
			return i, true
		}
	}
	return 0, false
}

// renewal_entry returns a copy of the tracked entry for id.
renewal_entry :: proc(sched: ^Renewal_Scheduler, id: u64) -> (Renewal_Entry, bool) {
	index, found := renewal_find_index(sched, id)
	if !found {
		return {}, false
	}
	return sched.entries[index], true
}

renewal_is_lost :: proc(sched: ^Renewal_Scheduler, id: u64) -> bool {
	entry, found := renewal_entry(sched, id)
	return found && entry.lost
}

// renewal_track starts tracking one granted lease. The caller owns
// the mapping itself; this only schedules its renewal.
@(require_results)
renewal_track :: proc(sched: ^Renewal_Scheduler, id: u64, transport: Transport, internal_port: u16, external: net.Endpoint, lease_seconds: u32, now: time.Time) -> Portmap_Error {
	if sched == nil {
		return invalid_error("renewal scheduler is nil")
	}
	if lease_seconds < MIN_ROUTER_LEASE || lease_seconds > MAX_ROUTER_LEASE {
		return invalid_error("router returned invalid lease duration")
	}
	if !endpoint_is_usable(external) {
		return invalid_error("router returned invalid external address")
	}
	if _, found := renewal_find_index(sched, id); found {
		return invalid_error("mapping already tracked")
	}
	entry := Renewal_Entry{
		id = id,
		transport = transport,
		internal_port = internal_port,
		external = external,
		granted_at = now,
		expires_at = time.time_add(now, time.Duration(i64(lease_seconds) * i64(time.Second))),
		next_at = time.time_add(now, renewal_half_with_jitter(sched, lease_seconds)),
	}
	if _, aerr := append(&sched.entries, entry); aerr != nil {
		return out_of_memory_error()
	}
	return {}
}

// renewal_remove stops tracking id. It reports whether id was tracked.
renewal_remove :: proc(sched: ^Renewal_Scheduler, id: u64) -> bool {
	index, found := renewal_find_index(sched, id)
	if !found {
		return false
	}
	last := len(sched.entries) - 1
	sched.entries[index] = sched.entries[last]
	_ = pop(&sched.entries)
	return true
}

renewal_queue_event :: proc(sched: ^Renewal_Scheduler, event: Renewal_Event) -> Portmap_Error {
	if _, aerr := append(&sched.pending, event); aerr != nil {
		return out_of_memory_error()
	}
	return {}
}

// renewal_record_success folds one granted renewal lease into the
// entry: expiry and the next renew time move to the new grant, the
// failure count resets, and an external-address change is queued for
// the next renewal_poll. The previous external endpoint and whether
// the address changed are returned.
@(require_results)
renewal_record_success :: proc(sched: ^Renewal_Scheduler, id: u64, now: time.Time, lease_seconds: u32, new_external: net.Endpoint) -> (old_external: net.Endpoint, changed: bool, err: Portmap_Error) {
	index, found := renewal_find_index(sched, id)
	if !found {
		return {}, false, invalid_error("mapping is not tracked")
	}
	if lease_seconds < MIN_ROUTER_LEASE || lease_seconds > MAX_ROUTER_LEASE {
		return {}, false, invalid_error("router returned invalid lease duration")
	}
	if !endpoint_is_usable(new_external) {
		return {}, false, invalid_error("router returned invalid external address")
	}
	entry := &sched.entries[index]
	old_external = entry.external
	changed = old_external.address != new_external.address
	if changed {
		event := Renewal_Event{kind = .External_Changed, id = id, transport = entry.transport, internal_port = entry.internal_port, old_external = old_external, new_external = new_external, attempts = entry.attempts, at = now}
		if qerr := renewal_queue_event(sched, event); qerr.kind != .None {
			return {}, false, qerr
		}
	}
	entry.external = new_external
	entry.granted_at = now
	entry.expires_at = time.time_add(now, time.Duration(i64(lease_seconds) * i64(time.Second)))
	entry.next_at = time.time_add(now, renewal_half_with_jitter(sched, lease_seconds))
	entry.attempts = 0
	entry.retry_pending = false
	entry.due_reported = false
	entry.lost = false
	return old_external, changed, {}
}

// renewal_record_failure schedules the next retry with doubling
// backoff capped at RENEWAL_BACKOFF_MAX, or reports the mapping lost
// when the granted lease has already expired.
@(require_results)
renewal_record_failure :: proc(sched: ^Renewal_Scheduler, id: u64, now: time.Time) -> (next_retry: time.Time, scheduled: bool, err: Portmap_Error) {
	index, found := renewal_find_index(sched, id)
	if !found {
		return {}, false, invalid_error("mapping is not tracked")
	}
	entry := &sched.entries[index]
	if entry.lost {
		return {}, false, {}
	}
	if entry.attempts < max(u32) {
		entry.attempts += 1
	}
	if time.diff(entry.expires_at, now) >= 0 {
		entry.lost = true
		entry.due_reported = true
		event := Renewal_Event{kind = .Lost, id = id, transport = entry.transport, internal_port = entry.internal_port, old_external = entry.external, new_external = entry.external, attempts = entry.attempts, at = now}
		if qerr := renewal_queue_event(sched, event); qerr.kind != .None {
			return {}, false, qerr
		}
		return {}, false, {}
	}
	next_retry = time.time_add(now, renewal_backoff_delay(entry.attempts))
	entry.next_at = next_retry
	entry.retry_pending = true
	entry.due_reported = false
	return next_retry, true, {}
}

// renewal_poll folds now into every entry and copies up to
// len(out_events) pending events into out_events, oldest first.
// Renew_Due fires once per renew/retry instant until the caller
// records an outcome; Lost fires once when a lease expires unrenewed;
// External_Changed events queued by renewal_record_success drain
// here too. Events that do not fit stay queued for the next poll.
@(require_results)
renewal_poll :: proc(sched: ^Renewal_Scheduler, now: time.Time, out_events: []Renewal_Event) -> (int, Portmap_Error) {
	if sched == nil {
		return 0, invalid_error("renewal scheduler is nil")
	}
	for i in 0 ..< len(sched.entries) {
		entry := &sched.entries[i]
		if entry.lost {
			continue
		}
		if time.diff(entry.expires_at, now) >= 0 {
			entry.lost = true
			entry.due_reported = true
			event := Renewal_Event{kind = .Lost, id = entry.id, transport = entry.transport, internal_port = entry.internal_port, old_external = entry.external, new_external = entry.external, attempts = entry.attempts, at = now}
			if qerr := renewal_queue_event(sched, event); qerr.kind != .None {
				return 0, qerr
			}
			continue
		}
		if !entry.due_reported && time.diff(entry.next_at, now) >= 0 {
			entry.due_reported = true
			event := Renewal_Event{kind = .Renew_Due, id = entry.id, transport = entry.transport, internal_port = entry.internal_port, old_external = entry.external, new_external = entry.external, attempts = entry.attempts, at = now}
			if qerr := renewal_queue_event(sched, event); qerr.kind != .None {
				return 0, qerr
			}
		}
	}
	count := min(len(out_events), len(sched.pending))
	copy(out_events[:count], sched.pending[:count])
	if count > 0 {
		copy(sched.pending[:], sched.pending[count:])
		for _ in 0 ..< count {
			_ = pop(&sched.pending)
		}
	}
	return count, {}
}

// renewal_next_deadline returns the earliest instant the caller
// should poll again: the soonest renew/retry time, capped at each
// lease expiry so a lost mapping is reported on time.
renewal_next_deadline :: proc(sched: ^Renewal_Scheduler) -> (time.Time, bool) {
	if sched == nil {
		return {}, false
	}
	best: time.Time
	found := false
	for i in 0 ..< len(sched.entries) {
		entry := &sched.entries[i]
		if entry.lost {
			continue
		}
		candidate := entry.next_at
		if time.diff(candidate, entry.expires_at) < 0 {
			candidate = entry.expires_at
		}
		if !found || time.diff(best, candidate) < 0 {
			best = candidate
			found = true
		}
	}
	return best, found
}
