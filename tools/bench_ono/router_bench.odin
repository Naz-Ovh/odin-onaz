package main

import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:time"
import "onaz:ono"

ROUTER_BATCH :: 100

// Router_Probe is where the looked-up path sits among the routes of one level.
Router_Probe :: enum {
	Mixed,
	First,
	Last,
	Miss,
}

Router_Case :: struct {
	name:   string,
	routes: int,
	probe:  Router_Probe,
}

ROUTER_CASES := [?]Router_Case{
	{"router-mixed-20", 20, .Mixed},
	{"router-level-20-first", 20, .First},
	{"router-level-20-last", 20, .Last},
	{"router-level-20-miss", 20, .Miss},
	{"router-level-100-first", 100, .First},
	{"router-level-100-last", 100, .Last},
	{"router-level-100-miss", 100, .Miss},
	{"router-level-1000-first", 1000, .First},
	{"router-level-1000-last", 1000, .Last},
	{"router-level-1000-miss", 1000, .Miss},
	{"router-level-10000-first", 10000, .First},
	{"router-level-10000-last", 10000, .Last},
	{"router-level-10000-miss", 10000, .Miss},
}

Route_Spec :: struct {
	method:  ono.Router_Method,
	pattern: string,
}

MIXED_ROUTES := [20]Route_Spec{
	{.Get, "/health"},
	{.Get, "/status"},
	{.Get, "/metrics"},
	{.Get, "/version"},
	{.Get, "/about"},
	{.Get, "/docs"},
	{.Post, "/login"},
	{.Post, "/logout"},
	{.Get, "/users/me"},
	{.Get, "/api/v1/status"},
	{.Get, "/users/:id"},
	{.Get, "/users/:id/posts"},
	{.Get, "/items/:id"},
	{.Get, "/orgs/:org/members"},
	{.Get, "/orders/:id/items"},
	{.Get, "/teams/:team/projects/:project"},
	{.Delete, "/files/:name/meta"},
	{.Get, "/files/*"},
	{.Get, "/assets/*"},
	{.Get, "/static/*"},
}

@(private)
build_router :: proc(r: ^ono.Router, rc: Router_Case) -> bool {
	ono.router_init(r)
	if rc.probe == .Mixed {
		for spec in MIXED_ROUTES {
			_ = ono.router_add(r, spec.method, spec.pattern) or_return
		}
	} else {
		buf: [32]u8
		for i in 0 ..< rc.routes {
			_ = ono.router_add(r, .Get, fmt.bprintf(buf[:], "/r%06d", i)) or_return
		}
	}
	ono.router_compile(r)
	return true
}

// router_measure returns CPU ns per match (wall time where CPU time is unavailable).
@(require_results)
router_measure :: proc(rc: Router_Case, budget: time.Duration) -> (ns_match: f64, ok: bool) {
	r: ono.Router
	defer ono.router_destroy(&r)
	if !build_router(&r, rc) {
		fmt.eprintln("router setup failed:", rc.name)
		return 0, false
	}
	paths := [3]string{"/api/v1/status", "/users/42", "/files/a/b/c"}
	buf: [32]u8
	expected := -1
	#partial switch rc.probe {
	case .First:
		expected = 0
	case .Last:
		expected = rc.routes - 1
	case .Miss:
		expected = rc.routes
	}
	if rc.probe != .Mixed {
		path := fmt.bprintf(buf[:], "/r%06d", expected)
		paths = {path, path, path}
	}
	want := rc.probe == .Miss ? ono.Router_Status.Not_Found : ono.Router_Status.Found
	params: [ono.MAX_PARAMS]ono.Param
	allow: [128]u8

	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&tracking)

	matches := 0
	bad := 0
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for time.tick_since(wall0) < budget {
		for _ in 0 ..< ROUTER_BATCH {
			res := ono.router_match(&r, "GET", paths[matches % len(paths)], &params, allow[:])
			if res.status != want || (rc.probe == .First || rc.probe == .Last) && res.route_index != expected {
				bad += 1
			}
			matches += 1
		}
	}
	wall := time.duration_seconds(time.tick_since(wall0))
	cpu := self_cpu_seconds() - cpu0
	context.allocator = old

	if bad != 0 || tracking.total_allocation_count != 0 {
		fmt.eprintln("router failed:", rc.name, "wrong =", bad, "allocations =", tracking.total_allocation_count)
		return 0, false
	}
	return (cpu > 0 ? cpu : wall) * 1.0e9 / f64(matches), true
}

// router_emit is the child mode that lets --compare measure another binary's router.
router_emit :: proc(name: string, budget: time.Duration) -> bool {
	for rc in ROUTER_CASES {
		if rc.name == name {
			ns := router_measure(rc, budget) or_return
			fmt.printfln("ns %.4f", ns)
			return true
		}
	}
	fmt.eprintln("unknown router case:", name)
	return false
}

// parse_router_output reads the line that router_emit prints.
@(require_results)
parse_router_output :: proc(out: string) -> (f64, bool) {
	if !strings.has_prefix(out, "ns ") {
		return 0, false
	}
	return strconv.parse_f64(strings.trim_space(out[3:]))
}
