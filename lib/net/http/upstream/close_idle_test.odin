package upstream

import "core:testing"

@(test)
test_close_idle_keeps_active_exchanges :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	r.f.reply = OK_REPLY
	p: Probe
	defer probe_free(&p)
	if !run_one(t, &r, &p, "/") {
		return
	}
	pump_for(&r.l, 10)
	testing.expect_value(t, client_stats(&r.c).idle, 1)
	client_close_idle(&r.c)
	testing.expect_value(t, client_stats(&r.c).idle, 0)
	testing.expect_value(t, client_stats(&r.c).connections, 0)

	// An active exchange is not touched by close_idle.
	r.f.delay_ms = 30
	done := 0
	p.counter = &done
	probe_reset(&p)
	probe_get(&p, "/")
	testing.expect_value(t, start(&r.c, &p.x), Error.None)
	client_close_idle(&r.c)
	testing.expect(t, pump_until(&r.l, &done, 1), "the active exchange ended")
	testing.expect_value(t, p.err, Error.None)
	testing.expect_value(t, string(p.body[:]), "hello")
}
