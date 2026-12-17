package dht

import "core:testing"
import "core:thread"
import "core:time"

at_ms :: proc(ms: int) -> time.Tick {
	return time.tick_add(time.Tick{}, time.Duration(ms) * time.Millisecond)
}

@(test)
test_rate_limiter_burst_drop_recover :: proc(t: ^testing.T) {
	limiter: Rate_Limiter
	testing.expect(t, rate_limiter_init(&limiter, Rate_Config{outgoing_per_sec = 2, incoming_per_sec = 2, burst = 2}, at_secs(0)), "limiter init failed")
	ip := make_address(192, 0, 2, 1, 6881).ip
	testing.expect(t, rate_allow_outgoing(&limiter, at_secs(0)), "outgoing 1 dropped")
	testing.expect(t, rate_allow_outgoing(&limiter, at_secs(0)), "outgoing 2 dropped")
	testing.expect(t, !rate_allow_outgoing(&limiter, at_secs(0)), "outgoing excess allowed")
	testing.expect(t, rate_allow_outgoing(&limiter, at_ms(500)), "outgoing did not recover at 500ms")
	testing.expect(t, !rate_allow_outgoing(&limiter, at_ms(500)), "second token at 500ms allowed")
	testing.expect(t, rate_allow_incoming4(&limiter, ip, at_secs(0)), "incoming 1 dropped")
	testing.expect(t, rate_allow_incoming4(&limiter, ip, at_secs(0)), "incoming 2 dropped")
	testing.expect(t, !rate_allow_incoming4(&limiter, ip, at_secs(0)), "incoming excess allowed")
	other := make_address(192, 0, 2, 2, 6881).ip
	testing.expect(t, rate_allow_incoming4(&limiter, other, at_secs(0)), "other IP blocked by first IP")
	testing.expect(t, rate_allow_incoming4(&limiter, ip, at_ms(1000)), "incoming did not recover at 1s")
}

@(test)
test_rate_limiter_unlimited_and_default_burst :: proc(t: ^testing.T) {
	zero: Rate_Limiter
	for _ in 0 ..< 20 {
		testing.expect(t, rate_allow_outgoing(&zero, at_secs(0)), "zero limiter dropped outgoing")
	}
	limited: Rate_Limiter
	testing.expect(t, rate_limiter_init(&limited, Rate_Config{incoming_per_sec = 1}, at_secs(0)), "init failed")
	ip6 := loopback_address6(6881).ip
	testing.expect(t, rate_allow_incoming6(&limited, ip6, at_secs(0)), "v6 first dropped")
	testing.expect(t, !rate_allow_incoming6(&limited, ip6, at_secs(0)), "v6 excess allowed")
	testing.expect(t, rate_allow_incoming6(&limited, ip6, at_secs(1)), "v6 did not recover")
}

@(test)
test_rate_limiter_node_outgoing :: proc(t: ^testing.T) {
	server, server_bound := make_test_node(t, node_filled(2))
	if server == nil {
		return
	}
	defer close_test_node(server)
	client := new(Node)
	defer free(client)
	opts := Node_Options{bind4 = loopback_address(0), query_timeout = 300 * time.Millisecond, rate = Rate_Config{outgoing_per_sec = 1, burst = 1}}
	_, _, client_ok := node_init_with_options(client, node_filled(1), opts, context.allocator)
	if !testing.expect(t, client_ok, "limited client init failed") {
		return
	}
	defer node_close(client)
	th := thread.create_and_start_with_data(rawptr(server), serve_thread)
	defer {
		node_request_stop(server)
		thread.join(th)
		thread.destroy(th)
	}
	server_contact := Contact{id = node_filled(2), addr = server_bound}
	testing.expect(t, node_ping(client, server_contact, 2 * time.Second), "first ping dropped")
	testing.expect(t, !node_ping(client, server_contact, 300 * time.Millisecond), "second ping within burst allowed")
}
