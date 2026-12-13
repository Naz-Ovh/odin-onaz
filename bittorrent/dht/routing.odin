package dht

// Kademlia routing table: XOR-distance k-buckets (K = 8) with health
// tracking, splitting only the bucket holding our own id, a single
// replacement candidate per full bucket, and closest-k lookup. Times
// are core:time Ticks; a response stays Good for FRESH_TIME.

import "core:mem"
import "core:time"

BUCKET_K :: 8
ID_BITS :: 160
FRESH_TIME :: 15 * time.Minute

Health :: enum {
	Good,
	Questionable,
	Bad,
}

Entry :: struct {
	contact:     Contact,
	response_at: time.Tick,
	query_at:    time.Tick,
	has_query:   bool,
	failures:    u8,
	secure:      bool,
}

Bucket :: struct {
	prefix:      Node_Id,
	depth:       int,
	entries:     [BUCKET_K]Entry,
	len:         int,
	replacement: Entry,
	has_repl:    bool,
	changed_at:  time.Tick,
}

// Table is owned by its allocator; destroy it with table_destroy.
Table :: struct {
	own:       Node_Id,
	buckets:   [dynamic]Bucket,
	allocator: mem.Allocator,
	ready:     bool,
}

// distance is the bytewise XOR of two ids.
distance :: proc(a, b: Node_Id) -> Node_Id {
	out: Node_Id
	for i in 0 ..< NODE_ID_SIZE {
		out[i] = a[i] ~ b[i]
	}
	return out
}

// xor_bucket_index is the index of the first differing bit (0..159), or
// ID_BITS (160) when the ids are equal.
xor_bucket_index :: proc(a, b: Node_Id) -> int {
	for i in 0 ..< ID_BITS {
		if id_bit(a, i) != id_bit(b, i) {
			return i
		}
	}
	return ID_BITS
}

id_bit :: proc "contextless" (id: Node_Id, index: int) -> bool {
	return id[index / 8] & (0x80 >> u8(index % 8)) != 0
}

bucket_contains :: proc(bucket: ^Bucket, id: Node_Id) -> bool {
	for i in 0 ..< bucket.depth {
		if id_bit(bucket.prefix, i) != id_bit(id, i) {
			return false
		}
	}
	return true
}

// entry_health: Bad after 2 failures; Good while the last response or
// query is younger than FRESH_TIME; otherwise Questionable.
entry_health :: proc(entry: ^Entry, now: time.Tick) -> Health {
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

// table_init creates the single depth-0 bucket. The zero Table is not
// usable; init it (or leave tables to node_init).
table_init :: proc(table: ^Table, own: Node_Id, now: time.Tick, allocator := context.allocator) -> bool {
	if table == nil || table.ready {
		return false
	}
	table.own = own
	table.allocator = allocator
	table.buckets = make([dynamic]Bucket, 0, allocator)
	bucket := Bucket{prefix = Node_Id{}, depth = 0, changed_at = now}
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

table_destroy :: proc(table: ^Table) {
	if table == nil {
		return
	}
	if table.buckets != nil {
		delete(table.buckets)
	}
	table^ = Table{}
}

find_bucket_index :: proc(table: ^Table, id: Node_Id) -> int {
	for i in 0 ..< len(table.buckets) {
		if bucket_contains(&table.buckets[i], id) {
			return i
		}
	}
	return -1
}

new_entry :: proc(contact: Contact, now: time.Tick) -> Entry {
	return Entry{contact = contact, response_at = now, secure = contact_is_secure(contact)}
}

// verified_contact inserts or refreshes a contact proven by a correctly
// addressed response. Returns false for our own id or allocator failure.
verified_contact :: proc(table: ^Table, contact: Contact, now: time.Tick) -> bool {
	if table == nil || !table.ready || contact.id == table.own {
		return false
	}
	for {
		index := find_bucket_index(table, contact.id)
		if index < 0 {
			return false
		}
		if verified_into_bucket(table, index, contact, now) {
			return true
		}
		// The bucket was split; loop to find the (new) containing bucket.
	}
}

// verified_into_bucket returns true when the contact settled (inserted,
// refreshed, replaced Bad, or parked as replacement). False means the
// caller split this bucket and must retry.
// Access is by index, re-resolved on every use: split_bucket appends
// to table.buckets and may reallocate it, so no pointer into the
// array is ever held across a mutation or the split call.
verified_into_bucket :: proc(table: ^Table, index: int, contact: Contact, now: time.Tick) -> bool {
	for i in 0 ..< table.buckets[index].len {
		if table.buckets[index].entries[i].contact.id == contact.id {
			table.buckets[index].entries[i] = new_entry(contact, now)
			table.buckets[index].changed_at = now
			return true
		}
	}
	fresh := new_entry(contact, now)
	for i in 0 ..< table.buckets[index].len {
		if entry_health(&table.buckets[index].entries[i], now) == .Bad {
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
	if bucket_contains(&table.buckets[index], table.own) && table.buckets[index].depth < ID_BITS {
		return split_bucket(table, index, now)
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

// split_bucket splits bucket index on the own-id path and returns false
// so the insert retries against the new child buckets.
split_bucket :: proc(table: ^Table, index: int, now: time.Tick) -> bool {
	old := table.buckets[index]
	depth := old.depth
	old.depth += 1
	prefix := old.prefix
	prefix[depth / 8] |= 0x80 >> u8(depth % 8)
	right := Bucket{prefix = prefix, depth = depth + 1, changed_at = now}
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
		old.entries[i] = Entry{}
	}
	old.len = left_len
	table.buckets[index] = old
	if _, err := append(&table.buckets, right); err != nil {
		return true // Out of memory: keep the unsplit bucket, drop the insert.
	}
	return false
}

// seen_query stamps the query time of a known contact. False if unknown.
seen_query :: proc(table: ^Table, contact: Contact, now: time.Tick) -> bool {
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

// mark_failed counts a failure; at 2 the entry turns Bad and a Good
// replacement (if parked) takes its slot.
mark_failed :: proc(table: ^Table, contact: Contact, now: time.Tick) {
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
			if entry_health(&bucket.entries[j], now) == .Bad && bucket.has_repl &&
			   entry_health(&bucket.replacement, now) == .Good {
				bucket.entries[j] = bucket.replacement
				bucket.has_repl = false
				bucket.changed_at = now
			}
			return
		}
	}
}

// mark_good is an alias for verified_contact (a fresh response).
mark_good :: proc(table: ^Table, contact: Contact, now: time.Tick) -> bool {
	return verified_contact(table, contact, now)
}

contact_less_than :: proc(a, b: Contact, target: Node_Id) -> bool {
	da := distance(a.id, target)
	db := distance(b.id, target)
	for i in 0 ..< NODE_ID_SIZE {
		if da[i] != db[i] {
			return da[i] < db[i]
		}
	}
	return false
}

// closest_nodes fills out (at most len(out), capped at BUCKET_K after
// sorting when k <= 0) with the closest contacts to target, sorted by
// XOR distance. good_only keeps only Good entries, else all non-Bad.
closest_nodes :: proc(table: ^Table, target: Node_Id, now: time.Tick, good_only: bool, out: []Contact) -> int {
	if table == nil || !table.ready || len(out) == 0 {
		return 0
	}
	count := 0
	for i in 0 ..< len(table.buckets) {
		bucket := &table.buckets[i]
		for j in 0 ..< bucket.len {
			health := entry_health(&bucket.entries[j], now)
			if (good_only && health == .Good) || (!good_only && health != .Bad) {
				if count < len(out) {
					out[count] = bucket.entries[j].contact
					count += 1
				}
			}
		}
	}
	sort_contacts_by_distance(out[:count], target)
	if count > BUCKET_K {
		count = BUCKET_K
	}
	return count
}

sort_contacts_by_distance :: proc(contacts: []Contact, target: Node_Id) {
	// Insertion sort: out is capped by the caller at a few hundred and
	// this keeps the comparator allocation-free (no slice.sort_by ctx).
	for i in 1 ..< len(contacts) {
		key := contacts[i]
		j := i
		for j > 0 && contact_less_than(key, contacts[j - 1], target) {
			contacts[j] = contacts[j - 1]
			j -= 1
		}
		contacts[j] = key
	}
}

// good_count counts Good entries. good_contacts fills out with up to
// len(out) Good contacts in bucket order.
good_count :: proc(table: ^Table, now: time.Tick) -> int {
	if table == nil || !table.ready {
		return 0
	}
	count := 0
	for i in 0 ..< len(table.buckets) {
		bucket := &table.buckets[i]
		for j in 0 ..< bucket.len {
			if entry_health(&bucket.entries[j], now) == .Good {
				count += 1
			}
		}
	}
	return count
}

good_contacts :: proc(table: ^Table, now: time.Tick, out: []Contact) -> int {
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
			if entry_health(&bucket.entries[j], now) == .Good {
				out[count] = bucket.entries[j].contact
				count += 1
			}
		}
	}
	return count
}

// oldest_questionable returns the least recently responded Questionable
// contact, for proactive pinging.
oldest_questionable :: proc(table: ^Table, now: time.Tick) -> (contact: Contact, ok: bool) {
	if table == nil || !table.ready {
		return Contact{}, false
	}
	best_at: time.Tick
	for i in 0 ..< len(table.buckets) {
		bucket := &table.buckets[i]
		for j in 0 ..< bucket.len {
			entry := &bucket.entries[j]
			if entry_health(entry, now) != .Questionable {
				continue
			}
			if !ok || time.tick_diff(entry.response_at, best_at) < 0 {
				best_at = entry.response_at
				contact = entry.contact
				ok = true
			}
		}
	}
	return contact, ok
}

// refresh_target picks the first bucket stale for at least FRESH_TIME,
// stamps it changed, and returns a random target inside its prefix.
refresh_target :: proc(table: ^Table, random_id: Node_Id, now: time.Tick) -> (target: Node_Id, ok: bool) {
	if table == nil || !table.ready {
		return Node_Id{}, false
	}
	for i in 0 ..< len(table.buckets) {
		bucket := &table.buckets[i]
		if time.tick_diff(bucket.changed_at, now) < FRESH_TIME {
			continue
		}
		target = random_id
		for bit_index in 0 ..< bucket.depth {
			mask := u8(0x80 >> u8(bit_index % 8))
			byte_index := bit_index / 8
			if id_bit(bucket.prefix, bit_index) {
				target[byte_index] |= mask
			} else {
				target[byte_index] &= ~mask
			}
		}
		bucket.changed_at = now
		return target, true
	}
	return Node_Id{}, false
}

// table_contains reports whether a contact id is already stored.
table_contains :: proc(table: ^Table, contact: Contact) -> bool {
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

// table_insert_at inserts contact stamped at tick at (persistence
// restore uses the zero tick so entries start Questionable). An
// already-stored id is left untouched and reports true.
table_insert_at :: proc(table: ^Table, contact: Contact, at: time.Tick) -> bool {
	if table == nil || !table.ready || contact.id == table.own {
		return false
	}
	if table_contains(table, contact) {
		return true
	}
	for {
		index := find_bucket_index(table, contact.id)
		if index < 0 {
			return false
		}
		if verified_into_bucket(table, index, contact, at) {
			return true
		}
	}
}
// table_bucket_count exposes the bucket count (tests, diagnostics).
table_bucket_count :: proc(table: ^Table) -> int {
	if table == nil {
		return 0
	}
	return len(table.buckets)
}