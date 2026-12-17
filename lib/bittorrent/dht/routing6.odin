package dht

// IPv6 routing table (BEP 32): the same XOR-distance k-bucket design
// as routing.odin, storing Contact6. Kept as a separate table so the
// IPv4 table and its procs stay compatible; the two tables share the
// distance, bit and health helpers from routing.odin.

import "core:mem"
import "core:time"

Entry6 :: struct {
	contact:     Contact6,
	response_at: time.Tick,
	query_at:    time.Tick,
	has_query:   bool,
	failures:    u8,
	secure:      bool,
}

Bucket6 :: struct {
	prefix:      Node_Id,
	depth:       int,
	entries:     [BUCKET_K]Entry6,
	len:         int,
	replacement: Entry6,
	has_repl:    bool,
	changed_at:  time.Tick,
}

// Table6 is owned by its allocator; destroy with table6_destroy.
Table6 :: struct {
	own:       Node_Id,
	buckets:   [dynamic]Bucket6,
	allocator: mem.Allocator,
	ready:     bool,
}

entry6_health :: proc(entry: ^Entry6, now: time.Tick) -> Health {
	if entry.failures >= 2 {
		return .Bad
	}
	last := entry.response_at
	if entry.has_query && time.tick_diff(last, entry.query_at) >= 0 {
		last = entry.query_at
	}
	age := time.tick_diff(last, now)
	if age < 0 || age < FRESH_TIME {
		return .Good
	}
	return .Questionable
}

// table6_init creates the single depth-0 bucket. The zero Table6 is
// not usable; init it (or leave tables to node_init_with_options).
table6_init :: proc(table: ^Table6, own: Node_Id, now: time.Tick, allocator := context.allocator) -> bool {
	if table == nil || table.ready {
		return false
	}
	table.own = own
	table.allocator = allocator
	table.buckets = make([dynamic]Bucket6, 0, allocator)
	bucket := Bucket6{prefix = Node_Id{}, depth = 0, changed_at = now}
	_, err := append(&table.buckets, bucket)
	if err != nil {
		delete(table.buckets)
		table.buckets = nil
		table.allocator = {}
		return false
	}
	table.ready = true
	return true
}

table6_destroy :: proc(table: ^Table6) {
	if table == nil {
		return
	}
	if table.buckets != nil {
		delete(table.buckets)
	}
	table^ = Table6{}
}

find_bucket6_index :: proc(table: ^Table6, id: Node_Id) -> int {
	for i in 0 ..< len(table.buckets) {
		if bucket6_contains(&table.buckets[i], id) {
			return i
		}
	}
	return -1
}

bucket6_contains :: proc(bucket: ^Bucket6, id: Node_Id) -> bool {
	for i in 0 ..< bucket.depth {
		if id_bit(bucket.prefix, i) != id_bit(id, i) {
			return false
		}
	}
	return true
}

new_entry6 :: proc(contact: Contact6, now: time.Tick) -> Entry6 {
	return Entry6{contact = contact, response_at = now, secure = contact6_is_secure(contact)}
}

// verified_contact6 inserts or refreshes a contact proven by a
// correctly addressed response. False for our own id or OOM.
verified_contact6 :: proc(table: ^Table6, contact: Contact6, now: time.Tick) -> bool {
	if table == nil || !table.ready || contact.id == table.own {
		return false
	}
	for {
		index := find_bucket6_index(table, contact.id)
		if index < 0 {
			return false
		}
		if verified_into_bucket6(table, index, contact, now) {
			return true
		}
	}
}

verified_into_bucket6 :: proc(table: ^Table6, index: int, contact: Contact6, now: time.Tick) -> bool {
	for i in 0 ..< table.buckets[index].len {
		if table.buckets[index].entries[i].contact.id == contact.id {
			table.buckets[index].entries[i] = new_entry6(contact, now)
			table.buckets[index].changed_at = now
			return true
		}
	}
	fresh := new_entry6(contact, now)
	for i in 0 ..< table.buckets[index].len {
		if entry6_health(&table.buckets[index].entries[i], now) == .Bad {
			table.buckets[index].entries[i] = fresh
			table.buckets[index].changed_at = now
			return true
		}
	}
	if table.buckets[index].len < BUCKET_K {
		table.buckets[index].entries[table.buckets[index].len] = fresh
		table.buckets[index].len += 1
		table.buckets[index].changed_at = now
		return true
	}
	if bucket6_contains(&table.buckets[index], table.own) && table.buckets[index].depth < ID_BITS {
		return split_bucket6(table, index, now)
	}
	if fresh.secure {
		oldest := -1
		for i in 0 ..< table.buckets[index].len {
			entry := &table.buckets[index].entries[i]
			if !entry.secure && (oldest < 0 || time.tick_diff(entry.response_at, table.buckets[index].entries[oldest].response_at) < 0) {
				oldest = i
			}
		}
		if oldest >= 0 {
			table.buckets[index].entries[oldest] = fresh
			table.buckets[index].changed_at = now
			return true
		}
	}
	table.buckets[index].replacement = fresh
	table.buckets[index].has_repl = true
	return true
}

split_bucket6 :: proc(table: ^Table6, index: int, now: time.Tick) -> bool {
	old := table.buckets[index]
	depth := old.depth
	old.depth += 1
	prefix := old.prefix
	prefix[depth / 8] |= 0x80 >> u8(depth % 8)
	right := Bucket6{prefix = prefix, depth = depth + 1, changed_at = now}
	left_len := 0
	for i in 0 ..< old.len {
		entry := old.entries[i]
		if id_bit(entry.contact.id, depth) {
			right.entries[right.len] = entry
			right.len += 1
		} else {
			old.entries[left_len] = entry
			left_len += 1
		}
	}
	for i in left_len ..< BUCKET_K {
		old.entries[i] = Entry6{}
	}
	old.len = left_len
	table.buckets[index] = old
	if _, err := append(&table.buckets, right); err != nil {
		return true
	}
	return false
}

// table6_contains reports whether a contact id is already stored.
table6_contains :: proc(table: ^Table6, contact: Contact6) -> bool {
	if table == nil || !table.ready {
		return false
	}
	for i in 0 ..< len(table.buckets) {
		for j in 0 ..< table.buckets[i].len {
			if table.buckets[i].entries[j].contact.id == contact.id {
				return true
			}
		}
	}
	return false
}

// table6_insert_at mirrors table_insert_at for IPv6 contacts.
table6_insert_at :: proc(table: ^Table6, contact: Contact6, at: time.Tick) -> bool {
	if table == nil || !table.ready || contact.id == table.own {
		return false
	}
	if table6_contains(table, contact) {
		return true
	}
	for {
		index := find_bucket6_index(table, contact.id)
		if index < 0 {
			return false
		}
		if verified_into_bucket6(table, index, contact, at) {
			return true
		}
	}
}

// seen_query6 stamps the query time of a known contact. False if unknown.
seen_query6 :: proc(table: ^Table6, contact: Contact6, now: time.Tick) -> bool {
	if table == nil || !table.ready {
		return false
	}
	for i in 0 ..< len(table.buckets) {
		bucket := &table.buckets[i]
		for j in 0 ..< bucket.len {
			if bucket.entries[j].contact == contact {
				bucket.entries[j].query_at = now
				bucket.entries[j].has_query = true
				return true
			}
		}
	}
	return false
}

// mark_failed6 counts a failure; at 2 the entry turns Bad and a Good
// replacement (if parked) takes its slot.
mark_failed6 :: proc(table: ^Table6, contact: Contact6, now: time.Tick) {
	if table == nil || !table.ready {
		return
	}
	for i in 0 ..< len(table.buckets) {
		bucket := &table.buckets[i]
		for j in 0 ..< bucket.len {
			if bucket.entries[j].contact != contact {
				continue
			}
			if bucket.entries[j].failures < max(u8) {
				bucket.entries[j].failures += 1
			}
			if entry6_health(&bucket.entries[j], now) == .Bad && bucket.has_repl && entry6_health(&bucket.replacement, now) == .Good {
				bucket.entries[j] = bucket.replacement
				bucket.has_repl = false
				bucket.changed_at = now
			}
			return
		}
	}
}

contact6_less_than :: proc(a, b: Contact6, target: Node_Id) -> bool {
	da := distance(a.id, target)
	db := distance(b.id, target)
	for i in 0 ..< NODE_ID_SIZE {
		if da[i] != db[i] {
			return da[i] < db[i]
		}
	}
	return false
}

// closest_nodes6 fills out with the closest IPv6 contacts to target,
// sorted by XOR distance (capped at BUCKET_K after sorting).
closest_nodes6 :: proc(table: ^Table6, target: Node_Id, now: time.Tick, good_only: bool, out: []Contact6) -> int {
	if table == nil || !table.ready || len(out) == 0 {
		return 0
	}
	count := 0
	for i in 0 ..< len(table.buckets) {
		bucket := &table.buckets[i]
		for j in 0 ..< bucket.len {
			health := entry6_health(&bucket.entries[j], now)
			if (good_only && health == .Good) || (!good_only && health != .Bad) {
				if count < len(out) {
					out[count] = bucket.entries[j].contact
					count += 1
				}
			}
		}
	}
	sort_contacts6_by_distance(out[:count], target)
	if count > BUCKET_K {
		count = BUCKET_K
	}
	return count
}

sort_contacts6_by_distance :: proc(contacts: []Contact6, target: Node_Id) {
	for i in 1 ..< len(contacts) {
		key := contacts[i]
		j := i
		for j > 0 && contact6_less_than(key, contacts[j - 1], target) {
			contacts[j] = contacts[j - 1]
			j -= 1
		}
		contacts[j] = key
	}
}

good_count6 :: proc(table: ^Table6, now: time.Tick) -> int {
	if table == nil || !table.ready {
		return 0
	}
	count := 0
	for i in 0 ..< len(table.buckets) {
		bucket := &table.buckets[i]
		for j in 0 ..< bucket.len {
			if entry6_health(&bucket.entries[j], now) == .Good {
				count += 1
			}
		}
	}
	return count
}

good_contacts6 :: proc(table: ^Table6, now: time.Tick, out: []Contact6) -> int {
	if table == nil || !table.ready {
		return 0
	}
	count := 0
	for i in 0 ..< len(table.buckets) {
		if count >= len(out) {
			break
		}
		bucket := &table.buckets[i]
		for j in 0 ..< bucket.len {
			if count >= len(out) {
				break
			}
			if entry6_health(&bucket.entries[j], now) == .Good {
				out[count] = bucket.entries[j].contact
				count += 1
			}
		}
	}
	return count
}

// table6_bucket_count exposes the bucket count (tests, diagnostics).
table6_bucket_count :: proc(table: ^Table6) -> int {
	if table == nil {
		return 0
	}
	return len(table.buckets)
}
