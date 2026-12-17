package dht

// Bootstrap (BEP 5/32): resolve well-known bootstrap host:port
// endpoints, probe each with find_node for our own id (any responder
// id accepted), then run iterative find_node searches until the
// routing tables hold enough Good nodes. Works from a fresh table
// with no saved state. Resolution is caller-suppliable (tests use a
// fake resolver); the default uses core:net resolve.

import "core:mem"
import "core:net"
import "core:time"

DEFAULT_BOOTSTRAP :: [4]string{"router.bittorrent.com:6881", "dht.transmissionbt.com:6881", "router.utorrent.com:6881", "dht.libtorrent.org:25401"}
BOOTSTRAP_MIN_GOOD :: 8
BOOTSTRAP_MAX_SEEDS :: 32

// Bootstrap_Resolver resolves one host:port string into out (both
// families when available) and returns how many entries it wrote.
// Returning 0 skips the endpoint. The default resolver is
// default_resolver; tests supply fakes for loopback nodes.
Bootstrap_Resolver :: proc(host_port: string, allocator: mem.Allocator, out: []Node_Address) -> int

// Bootstrap_Options configures node_bootstrap. Zero values mean:
// default endpoints, default resolver, 30s overall timeout,
// BOOTSTRAP_MIN_GOOD target, and the node's query timeout.
Bootstrap_Options :: struct {
	endpoints:     []string,
	resolver:      Bootstrap_Resolver,
	timeout:       time.Duration,
	min_good:      int,
	query_timeout: time.Duration,
}

default_resolver :: proc(host_port: string, allocator: mem.Allocator, out: []Node_Address) -> int {
	_ = allocator
	ep4, ep6, _ := net.resolve(host_port)
	n := 0
	if ip4, ok := ep4.address.(net.IP4_Address); ok && ep4.port > 0 && ep4.port <= int(max(u16)) {
		addr := Address{ip = ip4, port = u16(ep4.port)}
		if valid_address(addr) && n < len(out) {
			out[n] = addr
			n += 1
		}
	}
	if ip6, ok := ep6.address.(net.IP6_Address); ok && ep6.port > 0 && ep6.port <= int(max(u16)) {
		addr6 := Address6{ip = ip6, port = u16(ep6.port)}
		if valid_address6(addr6) && n < len(out) {
			out[n] = addr6
			n += 1
		}
	}
	return n
}

bootstrap_learn4 :: proc(learned: []Contact, count: ^int, contact: Contact, own: Node_Id) {
	if contact.id == own {
		return
	}
	for i in 0 ..< count^ {
		if learned[i].id == contact.id || learned[i].addr == contact.addr {
			return
		}
	}
	if count^ >= len(learned) {
		return
	}
	learned[count^] = contact
	count^ += 1
}

bootstrap_learn6 :: proc(learned: []Contact6, count: ^int, contact: Contact6, own: Node_Id) {
	if contact.id == own {
		return
	}
	for i in 0 ..< count^ {
		if learned[i].id == contact.id || learned[i].addr == contact.addr {
			return
		}
	}
	if count^ >= len(learned) {
		return
	}
	learned[count^] = contact
	count^ += 1
}

bootstrap_fold :: proc(node: ^Node, resp: Response_Data) {
	for referred in resp.nodes {
		table_insert_at(&node.table, referred, time.Tick{})
	}
	if node.has_table6 {
		for referred6 in resp.nodes6 {
			table6_insert_at(&node.table6, referred6, time.Tick{})
		}
	}
}

bootstrap_good_total :: proc(node: ^Node) -> int {
	now := time.tick_now()
	total := good_count(&node.table, now)
	if node.has_table6 {
		total += good_count6(&node.table6, now)
	}
	return total
}

// node_bootstrap probes the resolved endpoints and iterates
// find_node on our own id until at least min_good Good nodes are
// known across both tables (or no progress is made). Returns the
// Good count and whether the target was reached.
node_bootstrap :: proc(node: ^Node, options: Bootstrap_Options) -> (good: int, ok: bool) {
	if node == nil || !node.ready {
		return 0, false
	}
	endpoints := options.endpoints
	default_eps_storage: [4]string = DEFAULT_BOOTSTRAP
	if len(endpoints) == 0 {
		endpoints = default_eps_storage[:]
	}
	resolver := options.resolver
	if resolver == nil {
		resolver = default_resolver
	}
	min_good := options.min_good if options.min_good > 0 else BOOTSTRAP_MIN_GOOD
	overall := options.timeout if options.timeout > 0 else 30 * time.Second
	deadline := time.tick_add(time.tick_now(), overall)
	query_timeout := options.query_timeout if options.query_timeout > 0 else node.query_timeout
	resolved: [BOOTSTRAP_MAX_SEEDS]Node_Address
	resolved_count := 0
	for endpoint in endpoints {
		if resolved_count >= len(resolved) {
			break
		}
		written := resolver(endpoint, node.allocator, resolved[resolved_count:])
		if written < 0 {
			written = 0
		}
		if written > len(resolved) - resolved_count {
			written = len(resolved) - resolved_count
		}
		resolved_count += written
	}
	learned4: [BOOTSTRAP_MAX_SEEDS]Contact
	learned4_count := 0
	learned6: [BOOTSTRAP_MAX_SEEDS]Contact6
	learned6_count := 0
	for i in 0 ..< resolved_count {
		now := time.tick_now()
		if time.tick_diff(now, deadline) <= 0 {
			break
		}
		this_timeout := min(query_timeout, time.tick_diff(now, deadline))
		switch dest in resolved[i] {
		case Address:
			resp: Response_Data
			if node_find_node_any(node, dest, node.id, this_timeout, &resp) {
				bootstrap_learn4(learned4[:], &learned4_count, Contact{id = resp.id, addr = dest}, node.id)
				bootstrap_fold(node, resp)
				response_data_destroy(&resp, node.allocator)
			}
		case Address6:
			if node.has_socket6 {
				resp6: Response_Data
				if node_find_node_any6(node, dest, node.id, this_timeout, &resp6) {
					bootstrap_learn6(learned6[:], &learned6_count, Contact6{id = resp6.id, addr = dest}, node.id)
					bootstrap_fold(node, resp6)
					response_data_destroy(&resp6, node.allocator)
				}
			}
		}
	}
	previous_good := -1
	stale_rounds := 0
	for _ in 0 ..< 16 {
		good_now := bootstrap_good_total(node)
		if good_now >= min_good {
			break
		}
		now := time.tick_now()
		remaining := time.tick_diff(now, deadline)
		if remaining <= 0 {
			break
		}
		if good_now == previous_good {
			stale_rounds += 1
			if stale_rounds >= 2 {
				break
			}
		} else {
			stale_rounds = 0
		}
		previous_good = good_now
		round_timeout := min(remaining, 4 * query_timeout)
		if node.has_socket {
			node_find_closest(node, node.id, learned4[:learned4_count], round_timeout)
		}
		if node.has_socket6 && learned6_count > 0 {
			node_find_closest6(node, node.id, learned6[:learned6_count], round_timeout)
		}
	}
	good = bootstrap_good_total(node)
	return good, good >= min_good
}
