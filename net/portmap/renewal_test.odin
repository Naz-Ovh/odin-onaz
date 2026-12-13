package portmap

// Renewal scheduler tests: caller-clock only, no sleeping. Renew
// times sit at half the granted lease plus bounded jitter, retries
// back off with a cap, expiry reports a lost mapping once, and an
// external-address change surfaces as an event.

import "core:net"
import "core:testing"
import "core:time"

renewal_test_endpoint :: proc(ip: net.IP4_Address, port: int) -> net.Endpoint {
	return net.Endpoint{address = ip, port = port}
}

@(test)
test_renewal_half_lease_with_jitter_bounds :: proc(t: ^testing.T) {
	t0 := time.Time{}
	sched: Renewal_Scheduler
	renewal_init(&sched, context.allocator, 42)
	defer renewal_destroy(&sched)
	external := renewal_test_endpoint(net.IP4_Address{203, 0, 113, 8}, 6881)
	for id in 1 ..= 40 {
		err := renewal_track(&sched, u64(id), .Tcp, 6881, external, 3600, t0)
		testing.expect(t, err.kind == .None, "renewal track should succeed")
		entry, found := renewal_entry(&sched, u64(id))
		testing.expect(t, found, "tracked entry should be found")
		wait := time.diff(t0, entry.next_at)
		testing.expect(t, wait >= 1620 * time.Second, "renew time below jitter bound")
		testing.expect(t, wait <= 1980 * time.Second, "renew time above jitter bound")
		testing.expect_value(t, time.diff(t0, entry.expires_at), time.Duration(3600 * time.Second))
	}
}

@(test)
test_renewal_deterministic_for_same_seed :: proc(t: ^testing.T) {
	t0 := time.Time{}
	external := renewal_test_endpoint(net.IP4_Address{203, 0, 113, 8}, 6881)
	first: Renewal_Scheduler
	renewal_init(&first, context.allocator, 7)
	defer renewal_destroy(&first)
	second: Renewal_Scheduler
	renewal_init(&second, context.allocator, 7)
	defer renewal_destroy(&second)
	_ = renewal_track(&first, 1, .Udp, 6881, external, 3600, t0)
	_ = renewal_track(&second, 1, .Udp, 6881, external, 3600, t0)
	entry_a, found_a := renewal_entry(&first, 1)
	entry_b, found_b := renewal_entry(&second, 1)
	testing.expect(t, found_a && found_b, "both schedulers should track")
	testing.expect_value(t, time.diff(entry_a.next_at, entry_b.next_at), time.Duration(0))
	zero_sched: Renewal_Scheduler
	defer renewal_destroy(&zero_sched)
	_ = renewal_track(&zero_sched, 9, .Tcp, 6881, external, 3600, t0)
	zero_entry, zero_found := renewal_entry(&zero_sched, 9)
	testing.expect(t, zero_found, "zero-value scheduler should track")
	zero_wait := time.diff(t0, zero_entry.next_at)
	testing.expect(t, zero_wait >= 1620 * time.Second && zero_wait <= 1980 * time.Second, "zero-value scheduler renew time out of bounds")
}

@(test)
test_renewal_due_backoff_cap_and_lost :: proc(t: ^testing.T) {
	t0 := time.Time{}
	sched: Renewal_Scheduler
	renewal_init(&sched, context.allocator, 1234)
	defer renewal_destroy(&sched)
	external := renewal_test_endpoint(net.IP4_Address{203, 0, 113, 8}, 6881)
	_ = renewal_track(&sched, 7, .Tcp, 6881, external, 120, t0)
	_ = renewal_track(&sched, 8, .Udp, 6881, external, 3600, t0)
	events: [8]Renewal_Event
	count, perr := renewal_poll(&sched, t0, events[:])
	testing.expect(t, perr.kind == .None, "poll should succeed")
	testing.expect_value(t, count, 0)
	entry7, _ := renewal_entry(&sched, 7)
	count, _ = renewal_poll(&sched, entry7.next_at, events[:])
	testing.expect_value(t, count, 1)
	if count == 1 {
		testing.expect(t, events[0].kind == .Renew_Due, "first event should be Renew_Due")
		testing.expect_value(t, events[0].id, u64(7))
		testing.expect_value(t, events[0].attempts, u32(0))
	}
	count, _ = renewal_poll(&sched, entry7.next_at, events[:])
	testing.expect_value(t, count, 0)
	next_retry, scheduled, ferr := renewal_record_failure(&sched, 7, entry7.next_at)
	testing.expect(t, ferr.kind == .None && scheduled, "first failure should schedule a retry")
	testing.expect_value(t, time.diff(entry7.next_at, next_retry), time.Duration(1 * time.Second))
	expires7 := time.time_add(t0, 120 * time.Second)
	count, _ = renewal_poll(&sched, expires7, events[:])
	seen_lost := false
	for i in 0 ..< count {
		if events[i].kind == .Lost && events[i].id == 7 {
			seen_lost = true
			testing.expect_value(t, events[i].attempts, u32(1))
		}
	}
	testing.expect(t, seen_lost, "expiry should report the lost mapping")
	testing.expect(t, renewal_is_lost(&sched, 7), "entry 7 should be lost")
	count, _ = renewal_poll(&sched, expires7, events[:])
	testing.expect_value(t, count, 0)
	// Backoff sequence on the long lease: 1, 2, 4, ..., capped at 60s.
	now := t0
	expected := [8]time.Duration{1, 2, 4, 8, 16, 32, 60, 60}
	for step in 0 ..< len(expected) {
		retry_at, ok_retry, rerr := renewal_record_failure(&sched, 8, now)
		testing.expect(t, rerr.kind == .None && ok_retry, "failure should schedule a retry")
		testing.expect_value(t, time.diff(now, retry_at), time.Duration(u64(expected[step]) * u64(time.Second)))
		now = retry_at
	}
	// A failure recorded at expiry reports lost instead of retrying.
	expires8 := time.time_add(t0, 3600 * time.Second)
	_, scheduled_at_expiry, ferr2 := renewal_record_failure(&sched, 8, expires8)
	testing.expect(t, ferr2.kind == .None, "expiry failure should not error the scheduler")
	testing.expect(t, !scheduled_at_expiry, "no retry may be scheduled past expiry")
	count, _ = renewal_poll(&sched, expires8, events[:])
	seen_lost8 := false
	for i in 0 ..< count {
		if events[i].kind == .Lost && events[i].id == 8 {
			seen_lost8 = true
		}
	}
	testing.expect(t, seen_lost8, "queued lost report should drain")
	_, scheduled_after_lost, _ := renewal_record_failure(&sched, 8, expires8)
	testing.expect(t, !scheduled_after_lost, "lost entry must not schedule retries")
}

@(test)
test_renewal_external_change_and_remove :: proc(t: ^testing.T) {
	t0 := time.Time{}
	sched: Renewal_Scheduler
	renewal_init(&sched, context.allocator, 99)
	defer renewal_destroy(&sched)
	old_external := renewal_test_endpoint(net.IP4_Address{203, 0, 113, 8}, 6881)
	new_external := renewal_test_endpoint(net.IP4_Address{198, 51, 100, 9}, 6881)
	_ = renewal_track(&sched, 9, .Tcp, 6881, old_external, 3600, t0)
	_ = renewal_track(&sched, 10, .Udp, 6881, old_external, 3600, t0)
	testing.expect(t, renewal_remove(&sched, 10), "remove should find the entry")
	_, still_found := renewal_entry(&sched, 10)
	testing.expect(t, !still_found, "removed entry must be gone")
	testing.expect(t, !renewal_remove(&sched, 10), "second remove should miss")
	_, _, _ = renewal_record_failure(&sched, 9, t0)
	renewed_at := time.time_add(t0, 100 * time.Second)
	old_seen, changed, serr := renewal_record_success(&sched, 9, renewed_at, 3600, new_external)
	testing.expect(t, serr.kind == .None, "record success should succeed")
	testing.expect(t, changed, "new external address should be a change")
	testing.expect(t, old_seen == old_external, "old external endpoint should be returned")
	entry, _ := renewal_entry(&sched, 9)
	testing.expect_value(t, entry.attempts, u32(0))
	testing.expect(t, entry.external == new_external, "entry external should update")
	testing.expect_value(t, time.diff(renewed_at, entry.expires_at), time.Duration(3600 * time.Second))
	wait := time.diff(renewed_at, entry.next_at)
	testing.expect(t, wait >= 1620 * time.Second && wait <= 1980 * time.Second, "renewed renew time out of bounds")
	events: [4]Renewal_Event
	count, _ := renewal_poll(&sched, renewed_at, events[:])
	testing.expect_value(t, count, 1)
	if count == 1 {
		testing.expect(t, events[0].kind == .External_Changed, "event should be External_Changed")
		testing.expect(t, events[0].old_external == old_external, "event old endpoint differs")
		testing.expect(t, events[0].new_external == new_external, "event new endpoint differs")
	}
	_, changed_again, _ := renewal_record_success(&sched, 9, renewed_at, 3600, new_external)
	testing.expect(t, !changed_again, "same address must not report a change")
	count, _ = renewal_poll(&sched, renewed_at, events[:])
	testing.expect_value(t, count, 0)
	fresh_entry, _ := renewal_entry(&sched, 9)
	deadline, has_deadline := renewal_next_deadline(&sched)
	testing.expect(t, has_deadline, "live entry should have a deadline")
	testing.expect_value(t, time.diff(renewed_at, deadline), time.diff(renewed_at, fresh_entry.next_at))
	bad_err := renewal_track(&sched, 9, .Tcp, 6881, new_external, 3600, t0)
	testing.expect(t, bad_err.kind == .Invalid, "duplicate track should be invalid")
	bad_lease := renewal_track(&sched, 11, .Tcp, 6881, new_external, 1, t0)
	testing.expect(t, bad_lease.kind == .Invalid, "implausible lease should be invalid")
}
