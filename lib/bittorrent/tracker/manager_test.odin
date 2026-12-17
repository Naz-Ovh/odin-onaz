package tracker

// Tracker manager state-machine tests: deterministic, driven by an
// explicit clock. Multi-hash scrape tests cover the HTTP URL/parse and
// UDP wire codecs.

import "core:strings"
import "core:testing"

mgr_resp :: proc(interval: u64, min_interval: u64, has_min: bool) -> Announce_Response {
	resp := Announce_Response{interval = interval}
	if has_min {
		resp.min_interval = min_interval
	}
	return resp
}

manager_ok :: proc(t: ^testing.T, tiers: [][]string, seed: u64) -> Tracker_Manager {
	m, err := tracker_manager_init(tiers, seed)
	if !testing.expect(t, err.kind == .None, "manager init failed") {
		return Tracker_Manager{}
	}
	return m
}

@(test)
test_manager_tier_promotion_and_failover :: proc(t: ^testing.T) {
	tiers := [][]string{
		{"http://a.example/announce", "http://b.example/announce", "http://c.example/announce"},
		{"http://d.example/announce"},
	}
	m := manager_ok(t, tiers, 42)
	defer tracker_manager_destroy(&m)
	testing.expect_value(t, len(m.trackers), 4)
	testing.expect_value(t, len(m.tier_order), 2)
	order0 := [3]int{m.tier_order[0][0], m.tier_order[0][1], m.tier_order[0][2]}
	// First in shuffled tier 0 answers with Started and fails: the
	// manager must fail over to the next tracker in the same tier.
	a1 := tracker_manager_next_action(&m, 0)
	testing.expect(t, a1.kind == .Announce && a1.tracker_index == order0[0], "first action mismatch")
	testing.expect_value(t, a1.event, Announce_Event.Started)
	tracker_manager_on_failure(&m, 0)
	// In-flight actions are idempotent until a result is reported.
	a2 := tracker_manager_next_action(&m, 0)
	testing.expect(t, a2.kind == .Announce && a2.tracker_index == order0[1], "failover order mismatch")
	testing.expect_value(t, a2.event, Announce_Event.Started)
	tracker_manager_on_success(&m, mgr_resp(100, 0, false), 0)
	// Winner promoted to the front of its tier, rest keep order.
	testing.expect_value(t, m.tier_order[0][0], order0[1])
	testing.expect_value(t, m.tier_order[0][1], order0[0])
	testing.expect_value(t, m.tier_order[0][2], order0[2])
	// Third tracker is next while both others back off / wait interval.
	a3 := tracker_manager_next_action(&m, 0)
	testing.expect(t, a3.kind == .Announce && a3.tracker_index == order0[2], "third tracker mismatch")
	tracker_manager_on_failure(&m, 0)
	// Tier 1 is reached only after tier 0 is exhausted at this clock.
	a4 := tracker_manager_next_action(&m, 0)
	testing.expect(t, a4.kind == .Announce && a4.tier == 1, "tier failover mismatch")
	tracker_manager_on_failure(&m, 0)
	none := tracker_manager_next_action(&m, 0)
	testing.expect_value(t, none.kind, Tracker_Manager_Action_Kind.None)
	// Far in the future everything is due; tier 0 front (the promoted
	// winner) goes first, with a periodic (None) event.
	a5 := tracker_manager_next_action(&m, 100000)
	testing.expect(t, a5.kind == .Announce && a5.tracker_index == order0[1], "promoted tracker not first")
	testing.expect_value(t, a5.event, Announce_Event.None)
	tracker_manager_on_success(&m, mgr_resp(100, 0, false), 100000)
}

@(test)
test_manager_interval_and_min_interval :: proc(t: ^testing.T) {
	m := manager_ok(t, {{"http://only.example/announce"}}, 7)
	defer tracker_manager_destroy(&m)
	a := tracker_manager_next_action(&m, 100)
	testing.expect_value(t, a.event, Announce_Event.Started)
	tracker_manager_on_success(&m, mgr_resp(30, 60, true), 100)
	testing.expect_value(t, m.trackers[0].next_due, u64(160))
	testing.expect_value(t, tracker_manager_next_action(&m, 159).kind, Tracker_Manager_Action_Kind.None)
	due, has_due := tracker_manager_next_due(&m)
	testing.expect(t, has_due && due == 160, "next due mismatch")
	a2 := tracker_manager_next_action(&m, 160)
	testing.expect_value(t, a2.event, Announce_Event.None)
	tracker_manager_on_failure(&m, 160)
	// Backoff (>= 60s) and the retained 60s min interval both point at
	// >= 220; nothing may be due before that.
	testing.expect(t, m.trackers[0].next_due >= 220, "failure retry before min interval")
	testing.expect_value(t, tracker_manager_next_action(&m, 219).kind, Tracker_Manager_Action_Kind.None)
	when_due := m.trackers[0].next_due
	a3 := tracker_manager_next_action(&m, when_due)
	testing.expect_value(t, a3.kind, Tracker_Manager_Action_Kind.Announce)
	// A large min interval dominates a small interval on success.
	tracker_manager_on_success(&m, mgr_resp(10, 600, true), when_due)
	testing.expect_value(t, m.trackers[0].next_due, when_due + 600)
	testing.expect_value(t, tracker_manager_next_action(&m, when_due + 599).kind, Tracker_Manager_Action_Kind.None)
	testing.expect_value(t, tracker_manager_next_action(&m, when_due + 600).kind, Tracker_Manager_Action_Kind.Announce)
	tracker_manager_on_success(&m, mgr_resp(10, 600, true), when_due + 600)
}

@(test)
test_manager_backoff_grows_and_caps :: proc(t: ^testing.T) {
	testing.expect_value(t, tracker_manager_backoff_secs(0, 12345), u64(0))
	prev: u64 = 0
	for failure: u32 = 1; failure <= 12; failure += 1 {
		delay := tracker_manager_backoff_secs(failure, 999)
		testing.expect(t, delay >= prev, "backoff shrank")
		testing.expect(t, delay <= TRACKER_RETRY_CAP_SECS, "backoff over cap")
		prev = delay
	}
	testing.expect_value(t, tracker_manager_backoff_secs(1, 0), u64(60))
	testing.expect_value(t, tracker_manager_backoff_secs(2, 0), u64(120))
	testing.expect_value(t, tracker_manager_backoff_secs(7, 0), u64(3600))
	testing.expect_value(t, tracker_manager_backoff_secs(20, 59), u64(3600))
	testing.expect_value(t, tracker_manager_backoff_secs(1, 59), u64(119))
	// Jitter can never cross into the next doubling step before the cap.
	for failure: u32 = 1; failure <= 6; failure += 1 {
		lo := tracker_manager_backoff_secs(failure, 0)
		hi := tracker_manager_backoff_secs(failure, 59)
		next := tracker_manager_backoff_secs(failure + 1, 0)
		testing.expect(t, hi < next, "jitter overlap between steps")
		testing.expect(t, lo >= 60 && hi - lo <= 59, "jitter range wrong")
	}
}

@(test)
test_manager_event_sequence_and_stopped :: proc(t: ^testing.T) {
	m := manager_ok(t, {{"http://a.example/announce"}}, 99)
	defer tracker_manager_destroy(&m)
	a := tracker_manager_next_action(&m, 0)
	testing.expect_value(t, a.event, Announce_Event.Started)
	first := a.tracker_index
	tracker_manager_on_success(&m, mgr_resp(1000, 0, false), 0)
	// Periodic announce after the interval carries no event.
	testing.expect_value(t, tracker_manager_next_action(&m, 999).kind, Tracker_Manager_Action_Kind.None)
	p := tracker_manager_next_action(&m, 1000)
	testing.expect(t, p.tracker_index == first, "periodic went to another tracker")
	testing.expect_value(t, p.event, Announce_Event.None)
	tracker_manager_on_success(&m, mgr_resp(1000, 0, false), 1000)
	// Completed is urgent (bypasses the interval) and happens once.
	tracker_manager_mark_completed(&m)
	c := tracker_manager_next_action(&m, 1000)
	testing.expect(t, c.tracker_index == first, "completed tracker mismatch")
	testing.expect_value(t, c.event, Announce_Event.Completed)
	tracker_manager_on_success(&m, mgr_resp(1000, 0, false), 1000)
	tracker_manager_mark_completed(&m)
	testing.expect_value(t, tracker_manager_next_action(&m, 1000).kind, Tracker_Manager_Action_Kind.None)
	second_due := tracker_manager_next_action(&m, 2000)
	testing.expect_value(t, second_due.event, Announce_Event.None)
	tracker_manager_on_success(&m, mgr_resp(1000, 0, false), 2000)
	// Shutdown: only the contacted tracker gets a Stopped announce.
	tracker_manager_shutdown(&m)
	s := tracker_manager_next_action(&m, 2000)
	testing.expect_value(t, s.kind, Tracker_Manager_Action_Kind.Stopped)
	testing.expect_value(t, s.event, Announce_Event.Stopped)
	testing.expect(t, s.tracker_index == first, "stopped tracker mismatch")
	tracker_manager_on_failure(&m, 2000)
	testing.expect_value(t, tracker_manager_next_action(&m, 2000).kind, Tracker_Manager_Action_Kind.None)
}

@(test)
test_manager_shutdown_includes_failed_contacted :: proc(t: ^testing.T) {
	tiers := [][]string{{"http://a.example/announce", "http://b.example/announce"}}
	m := manager_ok(t, tiers, 5)
	defer tracker_manager_destroy(&m)
	order := [2]int{m.tier_order[0][0], m.tier_order[0][1]}
	a := tracker_manager_next_action(&m, 0)
	testing.expect_value(t, a.tracker_index, order[0])
	tracker_manager_on_failure(&m, 0)
	b := tracker_manager_next_action(&m, 0)
	testing.expect_value(t, b.tracker_index, order[1])
	tracker_manager_on_failure(&m, 0)
	tracker_manager_shutdown(&m)
	testing.expect_value(t, len(m.stop_queue), 2)
	s1 := tracker_manager_next_action(&m, 0)
	testing.expect(t, s1.kind == .Stopped && s1.tracker_index == order[0], "stopped order 1")
	tracker_manager_on_success(&m, mgr_resp(60, 0, false), 0)
	s2 := tracker_manager_next_action(&m, 0)
	testing.expect(t, s2.kind == .Stopped && s2.tracker_index == order[1], "stopped order 2")
	tracker_manager_on_success(&m, mgr_resp(60, 0, false), 0)
	testing.expect_value(t, tracker_manager_next_action(&m, 0).kind, Tracker_Manager_Action_Kind.None)
}

@(test)
test_manager_init_cleaning_and_validation :: proc(t: ^testing.T) {
	tiers := [][]string{
		{"", "  http://a.example/announce  ", "http://a.example/announce", "ftp://bad/announce"},
		{},
		{"udp://b.example:6969/announce"},
	}
	m := manager_ok(t, tiers, 3)
	defer tracker_manager_destroy(&m)
	testing.expect_value(t, len(m.trackers), 2)
	testing.expect_value(t, len(m.tier_order), 2)
	zero: Tracker_Manager
	testing.expect_value(t, tracker_manager_next_action(&zero, 0).kind, Tracker_Manager_Action_Kind.None)
	tracker_manager_destroy(&zero)
	_, err := tracker_manager_init({{"", "junk"}}, 1)
	testing.expect_value(t, err.kind, Tracker_Error_Kind.Invalid)
	_, err2 := tracker_manager_init(nil, 1)
	testing.expect_value(t, err2.kind, Tracker_Error_Kind.Invalid)
}

@(test)
test_scrape_multi_http :: proc(t: ^testing.T) {
	h1: [20]u8
	h2: [20]u8
	for i in 0 ..< 20 {
		h1[i] = 0xff
		h2[i] = 0x11
	}
	hashes := [][20]u8{h1, h2}
	url, uerr := build_scrape_url_multi("http://tracker.example/announce?passkey=abc", hashes)
	if !testing.expect(t, uerr.kind == .None, "multi scrape url failed") {
		return
	}
	defer delete(url)
	testing.expect(t, strings.contains(url, "/scrape?passkey=abc&info_hash=%FF%FF%FF"), "first hash missing")
	testing.expect(t, strings.contains(url, "&info_hash=%11%11%11"), "second hash missing")
	body := "d5:filesd20:\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xffd8:completei1e10:downloadedi2e10:incompletei3ee20:\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11d8:completei4e10:downloadedi5e10:incompletei6eeee"
	results, perr := parse_scrape_response_multi(transmute([]u8)body, hashes)
	if !testing.expect(t, perr.kind == .None, "multi scrape parse failed") {
		tracker_error_destroy(&perr)
		return
	}
	defer delete(results)
	testing.expect_value(t, len(results), 2)
	if len(results) == 2 {
		testing.expect_value(t, results[0].info_hash, h1)
		testing.expect_value(t, results[0].response.complete, u32(1))
		testing.expect_value(t, results[0].response.incomplete, u32(3))
		testing.expect_value(t, results[1].info_hash, h2)
		testing.expect_value(t, results[1].response.downloaded, u32(5))
		testing.expect_value(t, results[1].response.complete, u32(4))
	}
	missing, merr := parse_scrape_response_multi(transmute([]u8)body, {{0x42, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}})
	testing.expect(t, merr.kind != .None, "missing hash accepted")
	if len(missing) > 0 {
		delete(missing)
	}
	tracker_error_destroy(&merr)
	_, eerr := build_scrape_url_multi("http://tracker.example/announce", nil)
	testing.expect(t, eerr.kind != .None, "empty scrape url accepted")
	tracker_error_destroy(&eerr)
}

@(test)
test_scrape_multi_udp :: proc(t: ^testing.T) {
	h1: [20]u8
	h2: [20]u8
	for i in 0 ..< 20 {
		h1[i] = u8(i + 1)
		h2[i] = 0xa5
	}
	packet, perr := udp_scrape_request_multi(99, 7, {h1, h2})
	if !testing.expect(t, perr.kind == .None, "udp multi scrape request failed") {
		return
	}
	defer delete(packet)
	testing.expect_value(t, len(packet), 56)
	action, _ := get_u32_be(packet, 8)
	testing.expect_value(t, action, u32(2))
	testing.expect_value(t, packet[16], u8(1))
	testing.expect_value(t, packet[36], u8(0xa5))
	// Reply: header plus (seeders, downloaded, leechers) per hash.
	reply: [48]u8
	put_u32_be(reply[:], 0, 2)
	put_u32_be(reply[:], 4, 7)
	put_u32_be(reply[:], 8, 10)
	put_u32_be(reply[:], 12, 20)
	put_u32_be(reply[:], 16, 30)
	put_u32_be(reply[:], 28, 40)
	put_u32_be(reply[:], 32, 50)
	put_u32_be(reply[:], 36, 60)
	results, rerr := udp_parse_scrape_response_multi(reply[:], 2)
	if !testing.expect(t, rerr.kind == .None, "udp multi scrape parse failed") {
		return
	}
	defer delete(results)
	testing.expect_value(t, len(results), 2)
	if len(results) == 2 {
		testing.expect_value(t, results[0].response.complete, u32(10))
		testing.expect_value(t, results[0].response.downloaded, u32(20))
		testing.expect_value(t, results[0].response.incomplete, u32(30))
		testing.expect_value(t, results[1].response.complete, u32(40))
		testing.expect_value(t, results[1].response.incomplete, u32(60))
	}
	_, terr := udp_parse_scrape_response_multi(reply[:20], 2)
	testing.expect(t, terr.kind != .None, "truncated udp scrape accepted")
	tracker_error_destroy(&terr)
	_, aerr := udp_scrape_request_multi(99, 7, nil)
	testing.expect(t, aerr.kind != .None, "empty udp scrape accepted")
	tracker_error_destroy(&aerr)
}