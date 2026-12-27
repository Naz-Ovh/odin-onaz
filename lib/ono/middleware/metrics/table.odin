package metrics

import "core:mem"
import "core:sync"

// Per-loop Prometheus metrics. Every loop owns one shard and is its only writer; any thread may
// read a shard with relaxed atomics. Each shard occupies its own aligned memory so two loops never
// share a cache line.

@(private)
METHOD_NAMES := [8]string{"GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "other"}

@(private)
OTHER_METHOD :: 7

@(private)
METHOD_COUNT :: 8

@(private)
SHARD_ALIGN :: 128

@(private)
MIN_REQ_SLOTS :: 1024

@(private)
REQ_PER_ROUTE :: 8

@(private)
REQ_HASH_MUL :: u64(11400714819323198485)

// Shard is the private counter block of one loop. The owner writes only through
// relaxed atomic loads and stores: one writer means a load-add-store needs no atomic add, and
// relaxed is enough because the counters publish no other memory. Readers use relaxed loads so
// they see whole values without tearing and never block the loop.
Shard :: struct {
	next:        ^Shard,
	region:      []u8, // The shard's own block, or nil for the initial block and the kept total.
	in_progress: u64,
	req_keys:    []u64,
	req_counts:  []u64,
	hist_counts: []u64, // route_slots * bucket_count, non-cumulative finite buckets
	hist_total:  []u64, // route_slots
	hist_sum_ns: []u64, // route_slots
	body_bytes:  []u64, // route_slots
}

// Internal: the shared metrics table: per-route counters, shards and kept totals of stopped servers.
Table :: struct {
	allocator:    mem.Allocator,
	prefix:       string,
	routes:       []string,
	route_text:   []u8,
	buckets:      []f64,
	route_slots:  int, // len(routes) + 1; slot 0 is the empty route label
	bucket_count: int,
	req_cap:      int,
	req_shift:    uint,
	loops:        int,
	block:        []u8,
	shards:       []^Shard,
	kept:         ^Shard,
	kept_block:   []u8,
	shard_head:   ^Shard,
	shard_mutex:  sync.Mutex,
}

@(private)
load_u64 :: #force_inline proc "contextless" (p: ^u64) -> u64 {
	return sync.atomic_load_explicit(p, .Relaxed)
}

@(private)
store_u64 :: #force_inline proc "contextless" (p: ^u64, value: u64) {
	sync.atomic_store_explicit(p, value, .Relaxed)
}

@(private)
add_u64 :: #force_inline proc "contextless" (p: ^u64, delta: u64) {
	store_u64(p, load_u64(p) + delta)
}

@(private)
prefix_valid :: proc(prefix: string) -> bool {
	for i in 0 ..< len(prefix) {
		c := prefix[i]
		is_alpha := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
		if i == 0 {
			if !(is_alpha || c == '_' || c == ':') {
				return false
			}
		} else if !(is_alpha || (c >= '0' && c <= '9') || c == '_' || c == ':') {
			return false
		}
	}
	return true
}

@(private)
method_index :: #force_inline proc "contextless" (method: string) -> int {
	switch len(method) {
	case 3:
		if method == "GET" {
			return 0
		}
		if method == "PUT" {
			return 3
		}
	case 4:
		if method == "HEAD" {
			return 1
		}
		if method == "POST" {
			return 2
		}
	case 5:
		if method == "PATCH" {
			return 4
		}
	case 6:
		if method == "DELETE" {
			return 5
		}
	case 7:
		if method == "OPTIONS" {
			return 6
		}
	}
	return OTHER_METHOD
}

@(private)
make_key :: #force_inline proc "contextless" (slot, method: int, status: u16) -> u64 {
	return (u64(slot + 1) << 20) | (u64(method) << 16) | u64(status)
}

@(private)
key_hash :: #force_inline proc "contextless" (key: u64, shift: uint) -> int {
	return int((key * REQ_HASH_MUL) >> shift)
}

@(private)
req_find_slot :: proc(m: ^Table, s: ^Shard, key: u64) -> int {
	idx := key_hash(key, m.req_shift)
	mask := m.req_cap - 1
	for _ in 0 ..< m.req_cap {
		k := load_u64(&s.req_keys[idx])
		if k == key {
			return idx
		}
		if k == 0 {
			return -1
		}
		idx = (idx + 1) & mask
	}
	return -1
}

@(private)
req_add_count :: proc(m: ^Table, s: ^Shard, key: u64, delta: u64) {
	idx := key_hash(key, m.req_shift)
	mask := m.req_cap - 1
	for _ in 0 ..< m.req_cap {
		k := load_u64(&s.req_keys[idx])
		if k == key {
			add_u64(&s.req_counts[idx], delta)
			return
		}
		if k == 0 {
			store_u64(&s.req_keys[idx], key)
			store_u64(&s.req_counts[idx], delta)
			return
		}
		idx = (idx + 1) & mask
	}
	// The table is fixed and cannot grow. A full table keeps the series already held.
}

@(private)
req_add :: proc(m: ^Table, s: ^Shard, key: u64) {
	req_add_count(m, s, key, 1)
}

@(private)
shard_carve :: proc(region: []u8, off: ^int, $T: typeid, n: int) -> []T {
	off^ = mem.align_forward_int(off^, align_of(T))
	start := off^
	off^ += n * size_of(T)
	return mem.slice_ptr((^T)(&region[start]), n)
}

@(private)
shard_bytes :: proc(slots, bucket_count, req_cap: int) -> int {
	off := mem.align_forward_int(size_of(Shard), align_of(u64))
	off += req_cap * size_of(u64) * 2
	off += slots * bucket_count * size_of(u64)
	off += slots * size_of(u64) * 3
	return off
}

// Internal: checks loops, buckets and the name prefix. "" means valid, else the problem text.
validate :: proc(loops: int, buckets: []f64, name_prefix: string) -> string {
	if loops <= 0 {
		return "loops must be positive"
	}
	if len(buckets) == 0 {
		return "buckets must not be empty"
	}
	for b, i in buckets {
		bits := transmute(u64)b
		if ((bits >> 52) & 0x7ff) == 0x7ff {
			return "buckets must be finite"
		}
		if b < 0 {
			return "buckets must not be negative"
		}
		if i > 0 && b <= buckets[i - 1] {
			return "buckets must be strictly increasing"
		}
	}
	if !prefix_valid(name_prefix) {
		return "name prefix is not a valid metric name"
	}
	return ""
}

@(private)
clone_labels :: proc(m: ^Table, routes: []string, name_prefix: string, allocator: mem.Allocator) -> string {
	if len(name_prefix) > 0 {
		prefix_bytes, perr := make([]u8, len(name_prefix), allocator)
		if perr != nil {
			return "out of memory"
		}
		copy(prefix_bytes, transmute([]u8)name_prefix)
		m.prefix = string(prefix_bytes)
	}
	total_route_bytes := 0
	for route in routes {
		if len(route) > max(int) - total_route_bytes {
			return "routes are too long"
		}
		total_route_bytes += len(route)
	}
	m.route_slots = len(routes) + 1
	if len(routes) == 0 {
		return ""
	}
	labels, lerr := make([]string, len(routes), allocator)
	if lerr != nil {
		return "out of memory"
	}
	m.routes = labels
	if total_route_bytes == 0 {
		return ""
	}
	text, terr := make([]u8, total_route_bytes, allocator)
	if terr != nil {
		return "out of memory"
	}
	m.route_text = text
	off := 0
	for route, i in routes {
		copy(text[off:], transmute([]u8)route)
		m.routes[i] = string(text[off:off + len(route)])
		off += len(route)
	}
	return ""
}

@(private)
shard_setup :: proc(m: ^Table, s: ^Shard, region: []u8) {
	off := mem.align_forward_int(size_of(Shard), align_of(u64))
	s.req_keys = shard_carve(region, &off, u64, m.req_cap)
	s.req_counts = shard_carve(region, &off, u64, m.req_cap)
	s.hist_counts = shard_carve(region, &off, u64, m.route_slots * m.bucket_count)
	s.hist_total = shard_carve(region, &off, u64, m.route_slots)
	s.hist_sum_ns = shard_carve(region, &off, u64, m.route_slots)
	s.body_bytes = shard_carve(region, &off, u64, m.route_slots)
}

@(private)
calc_req_cap :: proc(m: ^Table) -> string {
	need := m.route_slots * REQ_PER_ROUTE
	if need < MIN_REQ_SLOTS {
		need = MIN_REQ_SLOTS
	}
	req_cap := 1
	log2_cap := 0
	for req_cap < need {
		req_cap <<= 1
		log2_cap += 1
	}
	if req_cap <= 0 || log2_cap <= 0 || log2_cap >= 63 {
		return "too many routes"
	}
	m.req_cap = req_cap
	m.req_shift = uint(64 - log2_cap)
	return ""
}

// table_init prepares the shared labels, buckets and kept total. It leaves loops and
// block empty so several servers can open shards later.
table_init :: proc(
	m: ^Table,
	routes: []string,
	buckets: []f64,
	name_prefix: string,
	allocator := context.allocator,
) -> (problem: string) {
	if m == nil {
		return "metrics table is nil"
	}
	m^ = Table{allocator = allocator}
	if problem = validate(1, buckets, name_prefix); problem != "" {
		return problem
	}
	if problem = clone_labels(m, routes, name_prefix, allocator); problem != "" {
		destroy(m)
		return problem
	}
	bucket_copy, berr := make([]f64, len(buckets), allocator)
	if berr != nil {
		destroy(m)
		return "out of memory"
	}
	copy(bucket_copy, buckets)
	m.buckets = bucket_copy
	m.bucket_count = len(buckets)
	if problem = calc_req_cap(m); problem != "" {
		destroy(m)
		return problem
	}
	kept_bytes := shard_bytes(m.route_slots, m.bucket_count, m.req_cap)
	kept_block, kerr := mem.alloc_bytes(max(kept_bytes, 1), align_of(u64), allocator)
	if kerr != nil {
		destroy(m)
		return "out of memory"
	}
	m.kept_block = kept_block
	mem.zero_slice(kept_block)
	kept := (^Shard)(&kept_block[0])
	shard_setup(m, kept, kept_block)
	m.kept = kept
	return ""
}

@(private)
alloc_initial_shards :: proc(m: ^Table, loops: int, allocator: mem.Allocator) -> string {
	data_bytes := shard_bytes(m.route_slots, m.bucket_count, m.req_cap)
	stride := mem.align_forward_int(data_bytes, SHARD_ALIGN)
	if stride <= 0 || loops > max(int) / stride {
		return "too many loops"
	}
	block, blkerr := mem.alloc_bytes(loops * stride, SHARD_ALIGN, allocator)
	if blkerr != nil {
		return "out of memory"
	}
	m.block = block
	mem.zero_slice(block)
	shards, serr := make([]^Shard, loops, allocator)
	if serr != nil {
		return "out of memory"
	}
	m.shards = shards
	for i in 0 ..< loops {
		region := block[i * stride:(i + 1) * stride]
		s := (^Shard)(&region[0])
		shard_setup(m, s, region)
		m.shards[i] = s
		s.next = m.shard_head
		m.shard_head = s
	}
	return ""
}

// init creates the per-loop shards and copies the label tables. It allocates all memory
// here; begin and end never allocate.
@(private)
init :: proc(
	m: ^Table,
	routes: []string,
	loops: int,
	buckets: []f64,
	name_prefix: string,
	allocator := context.allocator,
) -> (problem: string) {
	if m == nil {
		return "metrics table is nil"
	}
	m^ = Table{allocator = allocator}
	if loops <= 0 {
		return "loops must be positive"
	}
	if problem = table_init(m, routes, buckets, name_prefix, allocator); problem != "" {
		return problem
	}
	if problem = alloc_initial_shards(m, loops, allocator); problem != "" {
		destroy(m)
		return problem
	}
	m.loops = loops
	return ""
}

// open_shard makes one loop's shard and adds it to the table list.
open_shard :: proc(m: ^Table, allocator: mem.Allocator) -> ^Shard {
	if m == nil || m.req_cap <= 0 {
		return nil
	}
	data_bytes := shard_bytes(m.route_slots, m.bucket_count, m.req_cap)
	size := mem.align_forward_int(data_bytes, SHARD_ALIGN)
	block, err := mem.alloc_bytes(size, SHARD_ALIGN, allocator)
	if err != nil {
		return nil
	}
	mem.zero_slice(block)
	s := (^Shard)(&block[0])
	s.region = block
	shard_setup(m, s, block)
	sync.mutex_lock(&m.shard_mutex)
	s.next = m.shard_head
	m.shard_head = s
	sync.mutex_unlock(&m.shard_mutex)
	return s
}

@(private)
merge_shard :: proc(m: ^Table, dst, src: ^Shard) {
	add_u64(&dst.in_progress, load_u64(&src.in_progress))
	for idx in 0 ..< m.req_cap {
		key := load_u64(&src.req_keys[idx])
		if key == 0 {
			continue
		}
		count := load_u64(&src.req_counts[idx])
		if count > 0 {
			req_add_count(m, dst, key, count)
		}
	}
	for i in 0 ..< m.route_slots * m.bucket_count {
		add_u64(&dst.hist_counts[i], load_u64(&src.hist_counts[i]))
	}
	for i in 0 ..< m.route_slots {
		add_u64(&dst.hist_total[i], load_u64(&src.hist_total[i]))
		add_u64(&dst.hist_sum_ns[i], load_u64(&src.hist_sum_ns[i]))
		add_u64(&dst.body_bytes[i], load_u64(&src.body_bytes[i]))
	}
}

// close_shard removes a loop's shard, keeps its totals in the table and frees its block.
close_shard :: proc(m: ^Table, s: ^Shard, allocator: mem.Allocator) {
	if m == nil || s == nil {
		return
	}
	sync.mutex_lock(&m.shard_mutex)
	prev: ^Shard = nil
	cur := m.shard_head
	for cur != nil {
		if cur == s {
			if prev == nil {
				m.shard_head = cur.next
			} else {
				prev.next = cur.next
			}
			if m.kept != nil {
				merge_shard(m, m.kept, s)
			}
			break
		}
		prev = cur
		cur = cur.next
	}
	sync.mutex_unlock(&m.shard_mutex)
	if s.region != nil {
		_ = mem.free_bytes(s.region, allocator)
	}
}

// Internal: counts one request as in progress on s.
begin_shard :: #force_inline proc(s: ^Shard) {
	if s == nil {
		return
	}
	add_u64(&s.in_progress, 1)
}

// end_shard finishes one request on a shard. route -1 means no route matched.
end_shard :: proc(
	m: ^Table,
	s: ^Shard,
	route: int,
	method: string,
	status: u16,
	duration_ns, body_bytes: i64,
) {
	if m == nil || s == nil {
		return
	}
	progress := load_u64(&s.in_progress)
	if progress > 0 {
		store_u64(&s.in_progress, progress - 1)
	}
	slot := 0
	if route >= 0 && route + 1 < m.route_slots {
		slot = route + 1
	}
	method_idx := method_index(method)
	req_add(m, s, make_key(slot, method_idx, status))

	duration := duration_ns
	if duration < 0 {
		duration = 0
	}
	seconds := f64(duration) * 1e-9
	bucket := m.bucket_count
	for i in 0 ..< m.bucket_count {
		if seconds <= m.buckets[i] {
			bucket = i
			break
		}
	}
	if bucket < m.bucket_count {
		add_u64(&s.hist_counts[slot * m.bucket_count + bucket], 1)
	}
	add_u64(&s.hist_total[slot], 1)
	add_u64(&s.hist_sum_ns[slot], u64(duration))
	if body_bytes > 0 {
		add_u64(&s.body_bytes[slot], u64(body_bytes))
	}
}

// begin records one more request in progress on the loop's shard.
@(private)
begin :: proc(m: ^Table, loop: int) {
	if m == nil || loop < 0 || loop >= len(m.shards) {
		return
	}
	begin_shard(m.shards[loop])
}

// end finishes one request on the loop's shard. route -1 means no route matched.
@(private)
end :: proc(
	m: ^Table,
	loop, route: int,
	method: string,
	status: u16,
	duration_ns, body_bytes: i64,
) {
	if m == nil || loop < 0 || loop >= len(m.shards) {
		return
	}
	end_shard(m, m.shards[loop], route, method, status, duration_ns, body_bytes)
}

// destroy releases every slice, the copied labels and the shard blocks.
@(private)
destroy :: proc(m: ^Table) {
	if m == nil {
		return
	}
	alloc := m.allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	sync.mutex_lock(&m.shard_mutex)
	cur := m.shard_head
	m.shard_head = nil
	sync.mutex_unlock(&m.shard_mutex)
	for s := cur; s != nil; {
		next := s.next
		if s.region != nil {
			_ = mem.free_bytes(s.region, alloc)
		}
		s = next
	}
	if len(m.prefix) > 0 {
		delete(m.prefix, alloc)
	}
	if len(m.routes) > 0 {
		delete(m.routes, alloc)
	}
	if len(m.route_text) > 0 {
		delete(m.route_text, alloc)
	}
	if len(m.buckets) > 0 {
		delete(m.buckets, alloc)
	}
	if m.kept_block != nil {
		_ = mem.free_bytes(m.kept_block, alloc)
	}
	if m.block != nil {
		_ = mem.free_bytes(m.block, alloc)
	}
	if len(m.shards) > 0 {
		delete(m.shards, alloc)
	}
	m^ = {}
}
