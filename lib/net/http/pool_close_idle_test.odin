package http

import "base:runtime"
import "core:mem"
import "core:testing"

@(test)
test_pool_close_idle_keeps_pool_usable :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	server, base_url, th := start_pool_server(t, []string{OK_RESPONSE}, 0, false)
	defer runtime.delete(base_url, base_alloc)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	pool: Pool
	init_pool(&pool, Pool_Options{max_idle_per_origin = 4}, alloc)
	defer pool_close(&pool)
	initial := track.current_memory_allocated
	url := make_url(t, base_url, "/a")
	defer runtime.delete(url, base_alloc)
	conn_a, aerr := pool_checkout(&pool, url, {}, alloc)
	testing.expect(t, aerr == nil, "checkout A failed")
	conn_b, berr := pool_checkout(&pool, url, {}, alloc)
	testing.expect(t, berr == nil, "checkout B failed")
	conn_c, cerr := pool_checkout(&pool, url, {}, alloc)
	testing.expect(t, cerr == nil, "checkout C failed")
	for conn in ([]^Conn{conn_a, conn_b, conn_c}) {
		resp, body := exchange(t, conn, Request{method = .GET, url = url})
		testing.expect_value(t, string(body[:]), "ok")
		free_response(resp)
		runtime.delete(body)
	}
	pool_checkin(&pool, conn_a)
	pool_checkin(&pool, conn_b)
	testing.expect_value(t, pool_idle_count(&pool), 2)
	testing.expect_value(t, pool_close_idle(&pool), 2)
	testing.expect_value(t, pool_idle_count(&pool), 0)
	testing.expect(t, conn_c != nil && conn_c.open && !conn_c.broken, "in-use conn touched")
	resp_c, body_c := exchange(t, conn_c, Request{method = .GET, url = url})
	testing.expect_value(t, string(body_c[:]), "ok")
	free_response(resp_c)
	runtime.delete(body_c)
	pool_checkin(&pool, conn_c)
	testing.expect_value(t, pool_close_idle(&pool), 1)
	resp_p, body_p, perr := pool_request(&pool, Request{method = .GET, url = url}, {}, alloc)
	testing.expect(t, perr == nil, "pool_request after close_idle failed")
	testing.expect_value(t, string(body_p), "ok")
	free_response(resp_p, alloc)
	runtime.delete(body_p, alloc)
	testing.expect_value(t, pool_close_idle(&pool), 1)
	accepts, served := pool_server_counts(server)
	testing.expect_value(t, accepts, 4)
	testing.expect_value(t, served, 5)
	testing.expect_value(t, pool_idle_count(&pool), 0)
	testing.expect_value(t, track.current_memory_allocated, initial)
	testing.expect_value(t, len(track.bad_free_array), 0)
	pool_close(&pool)
	stop_pool_server(t, server, th)
}
