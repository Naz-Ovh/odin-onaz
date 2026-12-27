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
	Github_All, // Every one of the 130 routes, each with its own method.
	Github_Static, // One path without parameters.
	Github_Params4, // One path with four parameters.
	Github_Miss, // A path that walks deep into the tree and then fails.
	Github_Not_Allowed, // A path that exists, with a method that no route has.
	Rule_Hit, // A parameter with a rule that matches.
	Rule_Fall, // The rule does not match, and the plain parameter after it answers.
	Optional_Absent, // A route with an optional parameter, asked without it.
	Optional_Present, // The same route, asked with the parameter.
	All_Method, // A method that only an `all` route answers.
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
	{"router-github-130-all", 130, .Github_All},
	{"router-github-130-static", 130, .Github_Static},
	{"router-github-130-params4", 130, .Github_Params4},
	{"router-github-130-miss", 130, .Github_Miss},
	{"router-github-130-405", 130, .Github_Not_Allowed},
	{"router-rule-hit", 7, .Rule_Hit},
	{"router-rule-fallthrough", 7, .Rule_Fall},
	{"router-optional-absent", 7, .Optional_Absent},
	{"router-optional-present", 7, .Optional_Present},
	{"router-all-method", 7, .All_Method},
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

// GITHUB_ROUTES is our own list of 130 routes in the shape of the public GitHub REST API:
// 36 without parameters, then 1 to 4 parameters and three trailing wildcards.
GITHUB_ROUTES := [130]Route_Spec{
	{.Get, "/rate_limit"},
	{.Get, "/emojis"},
	{.Get, "/meta"},
	{.Get, "/octocat"},
	{.Get, "/zen"},
	{.Get, "/user"},
	{.Patch, "/user"},
	{.Get, "/user/repos"},
	{.Post, "/user/repos"},
	{.Get, "/user/emails"},
	{.Post, "/user/emails"},
	{.Delete, "/user/emails"},
	{.Get, "/user/followers"},
	{.Get, "/user/following"},
	{.Get, "/user/keys"},
	{.Post, "/user/keys"},
	{.Get, "/user/starred"},
	{.Get, "/user/subscriptions"},
	{.Get, "/user/orgs"},
	{.Get, "/user/issues"},
	{.Get, "/issues"},
	{.Get, "/gists"},
	{.Post, "/gists"},
	{.Get, "/gists/public"},
	{.Get, "/gists/starred"},
	{.Get, "/notifications"},
	{.Put, "/notifications"},
	{.Get, "/repositories"},
	{.Get, "/organizations"},
	{.Get, "/users"},
	{.Get, "/search/repositories"},
	{.Get, "/search/code"},
	{.Get, "/search/issues"},
	{.Get, "/search/users"},
	{.Get, "/search/commits"},
	{.Get, "/search/topics"},
	{.Get, "/users/:username"},
	{.Get, "/users/:username/repos"},
	{.Get, "/users/:username/followers"},
	{.Get, "/users/:username/following"},
	{.Get, "/users/:username/starred"},
	{.Get, "/users/:username/orgs"},
	{.Get, "/users/:username/gists"},
	{.Get, "/users/:username/keys"},
	{.Get, "/users/:username/events"},
	{.Get, "/orgs/:org"},
	{.Patch, "/orgs/:org"},
	{.Get, "/orgs/:org/repos"},
	{.Post, "/orgs/:org/repos"},
	{.Get, "/orgs/:org/members"},
	{.Get, "/orgs/:org/teams"},
	{.Post, "/orgs/:org/teams"},
	{.Get, "/orgs/:org/events"},
	{.Get, "/gists/:gist_id"},
	{.Patch, "/gists/:gist_id"},
	{.Delete, "/gists/:gist_id"},
	{.Get, "/gists/:gist_id/commits"},
	{.Get, "/gists/:gist_id/forks"},
	{.Post, "/gists/:gist_id/forks"},
	{.Get, "/gists/:gist_id/star"},
	{.Put, "/gists/:gist_id/star"},
	{.Delete, "/gists/:gist_id/star"},
	{.Get, "/teams/:team_id"},
	{.Patch, "/teams/:team_id"},
	{.Delete, "/teams/:team_id"},
	{.Get, "/teams/:team_id/members"},
	{.Get, "/teams/:team_id/repos"},
	{.Get, "/notifications/threads/:thread_id"},
	{.Patch, "/notifications/threads/:thread_id"},
	{.Get, "/user/keys/:key_id"},
	{.Delete, "/user/keys/:key_id"},
	{.Get, "/user/following/:username"},
	{.Put, "/user/following/:username"},
	{.Delete, "/user/following/:username"},
	{.Get, "/repos/:owner/:repo"},
	{.Patch, "/repos/:owner/:repo"},
	{.Delete, "/repos/:owner/:repo"},
	{.Get, "/repos/:owner/:repo/contributors"},
	{.Get, "/repos/:owner/:repo/languages"},
	{.Get, "/repos/:owner/:repo/teams"},
	{.Get, "/repos/:owner/:repo/tags"},
	{.Get, "/repos/:owner/:repo/branches"},
	{.Get, "/repos/:owner/:repo/collaborators"},
	{.Get, "/repos/:owner/:repo/commits"},
	{.Get, "/repos/:owner/:repo/comments"},
	{.Get, "/repos/:owner/:repo/issues"},
	{.Post, "/repos/:owner/:repo/issues"},
	{.Get, "/repos/:owner/:repo/pulls"},
	{.Post, "/repos/:owner/:repo/pulls"},
	{.Get, "/repos/:owner/:repo/releases"},
	{.Post, "/repos/:owner/:repo/releases"},
	{.Get, "/repos/:owner/:repo/forks"},
	{.Post, "/repos/:owner/:repo/forks"},
	{.Get, "/repos/:owner/:repo/stargazers"},
	{.Get, "/repos/:owner/:repo/subscribers"},
	{.Get, "/repos/:owner/:repo/labels"},
	{.Post, "/repos/:owner/:repo/labels"},
	{.Get, "/repos/:owner/:repo/milestones"},
	{.Get, "/repos/:owner/:repo/hooks"},
	{.Post, "/repos/:owner/:repo/hooks"},
	{.Get, "/repos/:owner/:repo/keys"},
	{.Get, "/repos/:owner/:repo/events"},
	{.Get, "/repos/:owner/:repo/readme"},
	{.Get, "/repos/:owner/:repo/stats/contributors"},
	{.Get, "/repos/:owner/:repo/git/refs"},
	{.Post, "/repos/:owner/:repo/git/refs"},
	{.Get, "/repos/:owner/:repo/commits/:sha"},
	{.Get, "/repos/:owner/:repo/issues/:issue_number"},
	{.Patch, "/repos/:owner/:repo/issues/:issue_number"},
	{.Get, "/repos/:owner/:repo/issues/:issue_number/comments"},
	{.Get, "/repos/:owner/:repo/pulls/:pull_number"},
	{.Patch, "/repos/:owner/:repo/pulls/:pull_number"},
	{.Put, "/repos/:owner/:repo/pulls/:pull_number/merge"},
	{.Get, "/repos/:owner/:repo/pulls/:pull_number/files"},
	{.Get, "/repos/:owner/:repo/releases/:release_id"},
	{.Delete, "/repos/:owner/:repo/releases/:release_id"},
	{.Get, "/repos/:owner/:repo/labels/:name"},
	{.Delete, "/repos/:owner/:repo/labels/:name"},
	{.Get, "/repos/:owner/:repo/milestones/:milestone_number"},
	{.Get, "/repos/:owner/:repo/hooks/:hook_id"},
	{.Delete, "/repos/:owner/:repo/hooks/:hook_id"},
	{.Get, "/repos/:owner/:repo/collaborators/:username"},
	{.Put, "/repos/:owner/:repo/collaborators/:username"},
	{.Delete, "/repos/:owner/:repo/collaborators/:username"},
	{.Get, "/repos/:owner/:repo/pulls/:pull_number/reviews/:review_id"},
	{.Delete, "/repos/:owner/:repo/issues/:issue_number/labels/:name"},
	{.Get, "/repos/:owner/:repo/actions/runs/:run_id/attempts/:attempt_number"},
	{.Get, "/repos/:owner/:repo/contents/*path"},
	{.Get, "/repos/:owner/:repo/zipball/*ref"},
	{.Get, "/repos/:owner/:repo/git/ref/*ref"},
}

// FEATURE_ROUTES is a small table with a rule, an optional parameter and an `all` route. The method
// "*" is `all`. The index of a route is the index of the expected answer in the feature probes.
FEATURE_ROUTES := [7]struct {
	method:  string,
	pattern: string,
}{
	{"GET", "/health"},
	{"GET", "/items/:id{[0-9]+}"},
	{"GET", "/items/:slug"},
	{"GET", "/posts/:type?"},
	{"GET", "/static/page"},
	{"*", "/hook/:name"},
	{"POST", "/hook/ping"},
}

// PARAM_SAMPLES are the values written for the first, second, third and fourth parameter.
PARAM_SAMPLES :: [4]string{"octocat", "hello-world", "1347", "80"}
WILDCARD_SAMPLE :: "docs/readme.md"

// Probe_Set is what one measurement asks the router, in a loop.
Probe_Set :: struct {
	methods:  []string,
	paths:    []string,
	expected: []int, // Route index for each path, or -1 when it is not checked.
	want:     ono.Router_Status,
}

@(private)
build_router :: proc(r: ^ono.Router, rc: Router_Case) -> bool {
	ono.router_init(r)
	#partial switch rc.probe {
	case .Mixed:
		for spec in MIXED_ROUTES {
			_ = ono.router_add(r, spec.method, spec.pattern) or_return
		}
	case .Github_All, .Github_Static, .Github_Params4, .Github_Miss, .Github_Not_Allowed:
		for spec in GITHUB_ROUTES {
			_ = ono.router_add(r, spec.method, spec.pattern) or_return
		}
	case .Rule_Hit, .Rule_Fall, .Optional_Absent, .Optional_Present, .All_Method:
		for spec in FEATURE_ROUTES {
			err: ono.Pattern_Error
			if spec.method == "*" {
				_, err = ono.router_add_all(r, spec.pattern)
			} else {
				_, err = ono.router_add_method(r, spec.method, spec.pattern)
			}
			if err != .None {
				return false
			}
		}
	case:
		buf: [32]u8
		for i in 0 ..< rc.routes {
			_ = ono.router_add(r, .Get, fmt.bprintf(buf[:], "/r%06d", i)) or_return
		}
	}
	ono.router_compile(r)
	return true
}

@(private)
method_text :: proc(m: ono.Router_Method) -> string {
	switch m {
	case .Get:
		return "GET"
	case .Head:
		return "HEAD"
	case .Post:
		return "POST"
	case .Put:
		return "PUT"
	case .Patch:
		return "PATCH"
	case .Delete:
		return "DELETE"
	case .Options:
		return "OPTIONS"
	}
	return ""
}

// concrete_path writes pattern with a sample for every parameter and wildcard.
@(private)
concrete_path :: proc(pattern: string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	samples := PARAM_SAMPLES
	param := 0
	rest := pattern
	for len(rest) > 0 {
		end := strings.index_byte(rest[1:], '/')
		seg := rest
		if end >= 0 {
			seg = rest[:end + 1]
			rest = rest[end + 1:]
		} else {
			rest = ""
		}
		// seg is "/" plus one segment.
		strings.write_byte(&b, '/')
		switch {
		case len(seg) > 1 && seg[1] == ':':
			strings.write_string(&b, samples[param])
			param += 1
		case len(seg) > 1 && seg[1] == '*':
			strings.write_string(&b, WILDCARD_SAMPLE)
		case:
			strings.write_string(&b, seg[1:])
		}
	}
	return strings.to_string(b)
}

@(private)
probe_set_destroy :: proc(set: ^Probe_Set, owned_paths: bool) {
	if owned_paths {
		for p in set.paths {
			delete(p)
		}
	}
	delete(set.methods)
	delete(set.paths)
	delete(set.expected)
	set^ = {}
}

@(private, require_results)
probe_set_make :: proc(rc: Router_Case, buf: []u8) -> (set: Probe_Set, owned_paths: bool) {
	set.want = .Found
	#partial switch rc.probe {
	case .Mixed:
		set.paths = make([]string, 3)
		set.paths[0], set.paths[1], set.paths[2] = "/api/v1/status", "/users/42", "/files/a/b/c"
		set.expected = make([]int, 3)
		set.expected[0], set.expected[1], set.expected[2] = -1, -1, -1
	case .First, .Last, .Miss:
		expected := 0
		if rc.probe == .Last {
			expected = rc.routes - 1
		} else if rc.probe == .Miss {
			expected = rc.routes
			set.want = .Not_Found
		}
		set.paths = make([]string, 1)
		set.paths[0] = fmt.bprintf(buf, "/r%06d", expected)
		set.expected = make([]int, 1)
		set.expected[0] = rc.probe == .Miss ? -1 : expected
	case .Github_All:
		owned_paths = true
		set.paths = make([]string, len(GITHUB_ROUTES))
		set.expected = make([]int, len(GITHUB_ROUTES))
		set.methods = make([]string, len(GITHUB_ROUTES))
		for spec, i in GITHUB_ROUTES {
			set.paths[i] = concrete_path(spec.pattern)
			set.expected[i] = i
			set.methods[i] = method_text(spec.method)
		}
	case .Github_Static, .Github_Params4, .Github_Miss, .Github_Not_Allowed:
		set.paths = make([]string, 1)
		set.expected = make([]int, 1)
		set.expected[0] = -1
		method := "GET"
		#partial switch rc.probe {
		case .Github_Static:
			set.paths[0] = "/search/repositories"
		case .Github_Params4:
			set.paths[0] = "/repos/octocat/hello-world/pulls/1347/reviews/80"
		case .Github_Miss:
			set.paths[0] = "/repos/octocat/hello-world/pulls/1347/nothing/here"
			set.want = .Not_Found
		case .Github_Not_Allowed:
			set.paths[0] = "/repos/octocat/hello-world/issues"
			method = "PUT"
			set.want = .Method_Not_Allowed
		}
		set.methods = make([]string, 1)
		set.methods[0] = method
	case .Rule_Hit, .Rule_Fall, .Optional_Absent, .Optional_Present, .All_Method:
		set.paths = make([]string, 1)
		set.expected = make([]int, 1)
		set.methods = make([]string, 1)
		set.methods[0] = "GET"
		#partial switch rc.probe {
		case .Rule_Hit:
			set.paths[0], set.expected[0] = "/items/12345", 1
		case .Rule_Fall:
			set.paths[0], set.expected[0] = "/items/hello", 2
		case .Optional_Absent:
			set.paths[0], set.expected[0] = "/posts", 3
		case .Optional_Present:
			set.paths[0], set.expected[0] = "/posts/news", 3
		case .All_Method:
			set.paths[0], set.expected[0] = "/hook/deploy", 5
			set.methods[0] = "PURGE"
		}
	}
	if set.methods == nil {
		set.methods = make([]string, len(set.paths))
		for &m in set.methods {
			m = "GET"
		}
	}
	return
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
	buf: [32]u8
	set, owned := probe_set_make(rc, buf[:])
	defer probe_set_destroy(&set, owned)
	params: [ono.MAX_PARAMS]ono.Param
	allow: [128]u8

	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&tracking)

	matches := 0
	bad := 0
	next := 0
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for time.tick_since(wall0) < budget {
		for _ in 0 ..< ROUTER_BATCH {
			res := ono.router_match(&r, set.methods[next], set.paths[next], &params, allow[:])
			want_index := set.expected[next]
			if res.status != set.want || (want_index >= 0 && res.route_index != want_index) {
				bad += 1
			}
			next += 1
			if next == len(set.paths) {
				next = 0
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
