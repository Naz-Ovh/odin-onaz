package ratelimit

import "core:mem"

// Recent_Entry holds a limiter and its links in a bounded least-recently-used list.
Recent_Entry :: struct {
	hash: u64,
	tat: i64,
	prev, next: int,
}

// Recent_Limiter stores at most the configured number of keyed GCRA states. Guard it externally.
Recent_Limiter :: struct {
	rate: Rate,
	entries: []Recent_Entry,
	table: []int,
	count: int,
	head, tail: int,
}

// recent_init allocates the table in the caller's allocator.
@(require_results)
recent_init :: proc(l: ^Recent_Limiter, rate: Rate, capacity: int, allocator: mem.Allocator) -> bool {
	if l == nil || !rate_valid(rate) || capacity <= 0 || capacity > max(int) / 4 || l.entries != nil {
		return false
	}
	n := 1
	for n < capacity * 2 {
		if n > max(int) / 2 {
			return false
		}
		n *= 2
	}
	entries, err := make([]Recent_Entry, capacity, allocator)
	if err != nil {
		return false
	}
	table, terr := make([]int, n, allocator)
	if terr != nil {
		delete(entries, allocator)
		return false
	}
	l.rate, l.entries, l.table = rate, entries, table
	return true
}

// recent_find locates a fingerprint or its insertion slot.
@(private)
recent_find :: proc(l: ^Recent_Limiter, hash: u64) -> (slot, index: int) {
	mask := len(l.table) - 1
	i := int(hash & u64(mask))
	for l.table[i] != 0 {
		index = l.table[i]
		if l.entries[index - 1].hash == hash {
			return i, index
		}
		i = (i + 1) & mask
	}
	return i, 0
}

// recent_remove_table removes an index and repairs the probe cluster.
@(private)
recent_remove_table :: proc(l: ^Recent_Limiter, hash: u64) {
	slot, _ := recent_find(l, hash)
	mask := len(l.table) - 1
	l.table[slot] = 0
	i := (slot + 1) & mask
	for l.table[i] != 0 {
		index := l.table[i]
		l.table[i] = 0
		dest, _ := recent_find(l, l.entries[index - 1].hash)
		l.table[dest] = index
		i = (i + 1) & mask
	}
}

// recent_front moves an existing index to the most recently used end.
@(private)
recent_front :: proc(l: ^Recent_Limiter, index: int) {
	if l.head == index {
		return
	}
	e := &l.entries[index - 1]
	if e.prev != 0 {
		l.entries[e.prev - 1].next = e.next
	}
	if e.next != 0 {
		l.entries[e.next - 1].prev = e.prev
	}
	if l.tail == index {
		l.tail = e.prev
	}
	e.prev, e.next = 0, l.head
	if l.head != 0 {
		l.entries[l.head - 1].prev = index
	}
	l.head = index
	if l.tail == 0 {
		l.tail = index
	}
}

// recent_allow accepts a caller-generated keyed fingerprint and evicts the oldest key when full.
recent_allow :: proc(l: ^Recent_Limiter, hash: u64, now_ns: i64) -> Decision {
	if l == nil || len(l.entries) == 0 {
		return {}
	}
	slot, index := recent_find(l, hash)
	if index != 0 {
		e := &l.entries[index - 1]
		decision, tat := gcra_eval(l.rate, e.tat, 1, now_ns)
		if decision.allowed {
			e.tat = tat
		}
		recent_front(l, index)
		return decision
	}
	decision, tat := gcra_eval(l.rate, 0, 1, now_ns)
	if !decision.allowed {
		return decision
	}
	if l.count == len(l.entries) {
		index = l.tail
		recent_remove_table(l, l.entries[index - 1].hash)
		recent_front(l, index)
		slot, _ = recent_find(l, hash)
	} else {
		l.count += 1
		index = l.count
		recent_front(l, index)
	}
	l.entries[index - 1].hash = hash
	l.entries[index - 1].tat = tat
	l.table[slot] = index
	return decision
}
