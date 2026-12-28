// Stress program: random task trees that check locals, stack buffers and temp memory after every stop.
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import sync "core:sync"
import "core:time"
import task "onaz:task/async"

DEFAULT_SECONDS :: 10
MAX_NODES :: 127
BUFFER_LEN :: 48

// Config holds the parsed command line.
Config :: struct {
	threads:    int,
	seconds:    int,
	seed:       u64,
	seed_given: bool,
}

// Shared_Counters is shared by all tasks here; the counters move only by atomic procs with default ordering.
Shared_Counters :: struct {
	tasks_done:        i32,
	detached_spawned:  i32,
	detached_done:     i32,
}

// Stress_Node is one pregenerated node; child entries are indices into the same array.
Stress_Node :: struct {
	id:             u64,
	seed:           u64,
	depth:          int,
	child_count:    int,
	children:       [3]int,
	child_detached: [3]bool,
	stops:          [3]u8,
	use_thread:     bool,
	thread_seed:    u64,
	thread_expected: u64,
	expected:       u64,
}

// Tree_Data owns the node array of one tree until its detached tasks are done.
Tree_Data :: struct {
	nodes_dyn: [dynamic]Stress_Node,
	nodes:     []Stress_Node,
}

// mix64 mixes one value with wrapping u64 arithmetic.
@(private)
mix64 :: proc(x: u64) -> u64 {
	z := x + u64(0x9E3779B97F4A7C15)
	z = (z ~ (z >> 30)) * u64(0xBF58476D1CE4E5B9)
	z = (z ~ (z >> 27)) * u64(0x94D049BB133111EB)
	return z ~ (z >> 31)
}

// rng_next advances a xorshift64star state owned by the caller.
@(private)
rng_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	state^ = x
	return x * u64(0x2545F4914F6CDD1D)
}

// mix_work is the short pure work run by async and thread stop tasks.
@(private)
mix_work :: proc(seed: u64) -> u64 {
	x := seed
	for _ in 0 ..< 64 {
		x = mix64(x)
	}
	return x
}

// pattern_byte returns the byte a buffer holds at one index for one seed.
@(private)
pattern_byte :: proc(seed: u64, i: int) -> u8 {
	return u8(mix64(seed + u64(i + 1) * u64(0x9E3779B97F4A7C15)) >> 56)
}

// fill_pattern fills a buffer with pattern bytes for one seed.
@(private)
fill_pattern :: proc(buf: []u8, seed: u64) {
	for i in 0 ..< len(buf) {
		buf[i] = pattern_byte(seed, i)
	}
}

// pattern_sum sums the pattern bytes without writing them.
@(private)
pattern_sum :: proc(seed: u64, n: int) -> u64 {
	sum: u64 = 0
	for i in 0 ..< n {
		sum += u64(pattern_byte(seed, i))
	}
	return sum
}

// own_formula returns the closed-form contribution of one node.
@(private)
own_formula :: proc(rec: Stress_Node) -> u64 {
	v := mix64(rec.seed ~ (rec.id + 1) * u64(0x9E3779B97F4A7C15))
	v += pattern_sum(rec.seed, BUFFER_LEN)
	v += pattern_sum(rec.seed ~ u64(0xB5297A4D), BUFFER_LEN)
	if rec.use_thread {
		v += rec.thread_expected
	}
	return v
}

// fail_node prints the first wrong value in a task and exits non-zero.
@(private)
fail_node :: proc(rec: Stress_Node, check: string, expected: u64, got: u64) {
	fmt.printfln("FAIL stress id=%d check=%s expected=%d got=%d", rec.id, check, expected, got)
	os.exit(1)
}

// check_state verifies locals, the stack buffer and the temp buffer of one task.
@(private)
check_state :: proc(rec: Stress_Node, local_a: u64, local_b: u64, buf: []u8, temp: []u8) {
	want_a := mix64(rec.seed ~ rec.id)
	if local_a != want_a {
		fail_node(rec, "local_a", want_a, local_a)
	}
	want_b := mix64(rec.id * u64(0x2545F4914F6CDD1D) + u64(rec.depth))
	if local_b != want_b {
		fail_node(rec, "local_b", want_b, local_b)
	}
	for i in 0 ..< len(buf) {
		want := pattern_byte(rec.seed, i)
		if buf[i] != want {
			fail_node(rec, "stack_buffer", u64(want), u64(buf[i]))
		}
	}
	for i in 0 ..< len(temp) {
		want := pattern_byte(rec.seed ~ u64(0xB5297A4D), i)
		if temp[i] != want {
			fail_node(rec, "temp_buffer", u64(want), u64(temp[i]))
		}
	}
}

// node_value runs one tree node: stops with checks, then awaited or detached children.
@(private)
node_value :: proc(tree: ^Tree_Data, index: int, shared: ^Shared_Counters, detached: bool) -> u64 {
	rec := tree.nodes[index]
	local_a := mix64(rec.seed ~ rec.id)
	local_b := mix64(rec.id * u64(0x2545F4914F6CDD1D) + u64(rec.depth))
	buf: [BUFFER_LEN]u8
	fill_pattern(buf[:], rec.seed)
	temp, terr := make([]u8, BUFFER_LEN, context.temp_allocator)
	if terr != nil {
		fail_node(rec, "temp_alloc", 0, u64(terr))
	}
	fill_pattern(temp, rec.seed ~ u64(0xB5297A4D))
	for s in 0 ..< 3 {
		kind := rec.stops[s]
		if kind == 0 {
			for _ in 0 ..< 3 {
				task.yield()
			}
		} else if kind == 1 {
			task.sleep(time.Duration(s + 1) * time.Millisecond)
		} else if kind == 2 {
			seed2 := rec.seed ~ (u64(0x51AB + s) * u64(0x9E3779B97F4A7C15))
			got := task.await(task.async(mix_work, seed2))
			want := mix_work(seed2)
			if got != want {
				fail_node(rec, "async_stop", want, got)
			}
		} else {
			seed2 := rec.seed ~ (u64(0x51AB + s) * u64(0x9E3779B97F4A7C15))
			got := task.await(task.thread(mix_work, seed2))
			want := mix_work(seed2)
			if got != want {
				fail_node(rec, "thread_stop", want, got)
			}
		}
		check_state(rec, local_a, local_b, buf[:], temp)
	}
	if rec.use_thread {
		got := task.await(task.thread(mix_work, rec.thread_seed))
		if got != rec.thread_expected {
			fail_node(rec, "thread_child", rec.thread_expected, got)
		}
		check_state(rec, local_a, local_b, buf[:], temp)
	}
	sum := own_formula(rec)
	for c in 0 ..< rec.child_count {
		child := rec.children[c]
		if rec.child_detached[c] {
			_ = sync.atomic_add(&shared.detached_spawned, 1)
			task.detach(task.async(node_value, tree, child, shared, true))
		} else {
			got := task.await(task.async(node_value, tree, child, shared, false))
			want := tree.nodes[child].expected
			if got != want {
				fail_node(rec, "child", want, got)
			}
			sum += got
		}
		check_state(rec, local_a, local_b, buf[:], temp)
	}
	_ = sync.atomic_add(&shared.tasks_done, 1)
	if detached {
		_ = sync.atomic_add(&shared.detached_done, 1)
	}
	return sum
}

// gen_node appends one node and its children and returns the node index.
@(private)
gen_node :: proc(rng: ^u64, tree: ^Tree_Data, depth_left: int, next_id: ^u64) -> int {
	index := len(tree.nodes_dyn)
	rec: Stress_Node
	rec.id = next_id^
	next_id^ += 1
	rec.seed = rng_next(rng)
	rec.depth = depth_left
	rec.stops = {u8(rng_next(rng) % 4), u8(rng_next(rng) % 4), u8(rng_next(rng) % 4)}
	rec.use_thread = rng_next(rng) % 4 == 0
	rec.thread_seed = rng_next(rng)
	if rec.use_thread {
		rec.thread_expected = mix_work(rec.thread_seed)
	}
	if _, aerr := append(&tree.nodes_dyn, rec); aerr != nil {
		fmt.printfln("FAIL stress check=gen_append expected=0 got=%d", aerr)
		os.exit(1)
	}
	if depth_left > 0 && len(tree.nodes_dyn) < MAX_NODES {
		child_count := int(rng_next(rng) % 4)
		tree.nodes_dyn[index].child_count = child_count
		for c in 0 ..< child_count {
			if len(tree.nodes_dyn) >= MAX_NODES {
				tree.nodes_dyn[index].child_count = c
				break
			}
			child := gen_node(rng, tree, depth_left - 1, next_id)
			tree.nodes_dyn[index].children[c] = child
			tree.nodes_dyn[index].child_detached[c] = rng_next(rng) % 5 == 0
		}
	}
	return index
}

// gen_tree builds one whole tree and fills every expected subtree sum.
@(private)
gen_tree :: proc(rng: ^u64, allocator: mem.Allocator) -> Tree_Data {
	tree: Tree_Data
	tree.nodes_dyn.allocator = allocator
	next_id: u64 = 0
	_ = gen_node(rng, &tree, 4, &next_id)
	for idx := len(tree.nodes_dyn) - 1; idx >= 0; idx -= 1 {
		rec := tree.nodes_dyn[idx]
		expected := own_formula(rec)
		for c in 0 ..< rec.child_count {
			if !rec.child_detached[c] {
				expected += tree.nodes_dyn[rec.children[c]].expected
			}
		}
		tree.nodes_dyn[idx].expected = expected
	}
	tree.nodes = tree.nodes_dyn[:]
	return tree
}

// flag_value returns the value after a --name=value or --name value argument.
@(private)
flag_value :: proc(args: []string, i: int, name: string) -> (value: string, used: int, ok: bool) {
	arg := args[i]
	if strings.has_prefix(arg, name) && len(arg) > len(name) && arg[len(name)] == '=' {
		return arg[len(name) + 1:], 1, true
	}
	if arg == name && i + 1 < len(args) {
		return args[i + 1], 2, true
	}
	return "", 0, false
}

// parse_config reads --threads, --seconds and --seed.
@(private)
parse_config :: proc() -> Config {
	cfg := Config{seconds = DEFAULT_SECONDS}
	i := 1
	for i < len(os.args) {
		value, used, is_flag := flag_value(os.args, i, "--threads")
		if is_flag {
			v, ok := strconv.parse_int(value, 10)
			if !ok {
				fmt.eprintfln("stress: bad --threads value")
				os.exit(2)
			}
			cfg.threads = v
			i += used
			continue
		}
		value, used, is_flag = flag_value(os.args, i, "--seconds")
		if is_flag {
			v, ok := strconv.parse_int(value, 10)
			if !ok || v < 0 {
				fmt.eprintfln("stress: bad --seconds value")
				os.exit(2)
			}
			cfg.seconds = v
			i += used
			continue
		}
		value, used, is_flag = flag_value(os.args, i, "--seed")
		if is_flag {
			v, ok := strconv.parse_int(value, 10)
			if !ok || v < 0 {
				fmt.eprintfln("stress: bad --seed value")
				os.exit(2)
			}
			cfg.seed = u64(v)
			cfg.seed_given = true
			i += used
			continue
		}
		fmt.eprintfln("stress: unknown argument", os.args[i])
		os.exit(2)
	}
	return cfg
}

main :: proc() {
	cfg := parse_config()
	seed := cfg.seed
	if !cfg.seed_given {
		seed = u64(time.to_unix_nanoseconds(time.now()))
	}
	if seed == 0 {
		seed = 0x2545F4914F6CDD1D
	}
	fmt.printfln("stress seconds=%d seed=%d threads=%d", cfg.seconds, seed, cfg.threads)
	task.start(task.Options {workers = cfg.threads})
	shared, serr := mem.new(Shared_Counters, context.allocator)
	if serr != nil {
		fmt.printfln("FAIL stress check=shared_alloc expected=0 got=%d", serr)
		os.exit(1)
	}
	rng := seed
	started := time.tick_now()
	limit := time.Duration(cfg.seconds) * time.Second
	trees := 0
	total_nodes := 0
	checksum: u64 = 0
	for time.tick_since(started) < limit {
		tree := gen_tree(&rng, context.allocator)
		total_nodes += len(tree.nodes)
		root := task.async(node_value, &tree, 0, shared, false)
		got := task.await(root)
		want := tree.nodes[0].expected
		if got != want {
			fmt.printfln("FAIL stress check=root expected=%d got=%d", want, got)
			os.exit(1)
		}
		checksum += got
		for sync.atomic_load(&shared.detached_spawned) > sync.atomic_load(&shared.detached_done) {
			task.sleep(time.Millisecond)
		}
		delete(tree.nodes_dyn)
		trees += 1
	}
	task.stop()
	tasks_done := int(sync.atomic_load(&shared.tasks_done))
	spawned := int(sync.atomic_load(&shared.detached_spawned))
	detached_done := int(sync.atomic_load(&shared.detached_done))
	_ = mem.free(shared, context.allocator)
	if tasks_done != total_nodes || spawned != detached_done {
		fmt.printfln(
			"FAIL stress check=counters expected_tasks=%d got_tasks=%d expected_detached=%d got_detached=%d",
			total_nodes,
			tasks_done,
			spawned,
			detached_done,
		)
		os.exit(1)
	}
	fmt.printfln("stress ok trees=%d tasks=%d detached=%d checksum=%d seed=%d", trees, tasks_done, detached_done, checksum, seed)
}
