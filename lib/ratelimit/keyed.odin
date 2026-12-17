// Bounded-memory open-addressed keyed GCRA limiter (one flat slot table).
package ratelimit

import "base:runtime"
import "core:mem"

// Slot stores a 64-bit key fingerprint and its GCRA theoretical arrival time.
Slot :: struct {
	hash:   u64,
	tat_ns: i64,
	used:   bool,
}

// Keyed_Limiter is not thread-safe; guard it externally if shared.
Keyed_Limiter :: struct {
	rate:      Rate,
	slots:     []Slot,
	mask:      int,
	count:     int,
	allocator: runtime.Allocator,
}

// hash_key is FNV-1a 64-bit over the key bytes.
@(private)
hash_key :: proc(key: string) -> u64 {
	h := u64(0xcbf29ce484222325)
	for i in 0 ..< len(key) {
		h ~= u64(key[i])
		h *= u64(0x100000001b3)
	}
	return h
}

// keyed_init allocates one power-of-two slot table; hot calls never allocate.
@(require_results)
keyed_init :: proc(kl: ^Keyed_Limiter, rate: Rate, capacity: int, allocator := context.allocator) -> bool {
	if kl == nil || !rate_valid(rate) || capacity <= 0 || kl.slots != nil {
		return false
	}
	target := u64(capacity)
	p := u64(1)
	for p < target {
		if p > u64(1) << 62 {
			return false
		}
		p <<= 1
	}
	if p > u64(max(int) / size_of(Slot)) {
		return false
	}
	n := int(p)
	slots, err := make([]Slot, n, allocator)
	if err != nil {
		return false
	}
	mem.zero(raw_data(slots), n * size_of(Slot))
	kl.rate = rate
	kl.slots = slots
	kl.mask = n - 1
	kl.count = 0
	kl.allocator = allocator
	return true
}

// keyed_destroy frees the slot table and clears the limiter.
keyed_destroy :: proc(kl: ^Keyed_Limiter) {
	if kl == nil {
		return
	}
	if kl.slots != nil {
		runtime.delete(kl.slots, kl.allocator)
	}
	kl^ = {}
}

// keyed_active_count returns the number of occupied slots.
keyed_active_count :: proc(kl: ^Keyed_Limiter) -> int {
	if kl == nil {
		return 0
	}
	return kl.count
}

// slot_remove deletes one slot and backward-shifts the following probe cluster.
@(private)
slot_remove :: proc(kl: ^Keyed_Limiter, at: int) {
	slots := kl.slots
	mask := kl.mask
	capacity := len(slots)
	hole := at
	slots[hole] = {}
	i := (hole + 1) & mask
	for slots[i].used {
		home := int(slots[i].hash & u64(mask))
		dist_i := (i - home + capacity) & mask
		dist_hole := (hole - home + capacity) & mask
		if dist_hole < dist_i {
			slots[hole] = slots[i]
			slots[i] = {}
			hole = i
		}
		i = (i + 1) & mask
	}
	kl.count -= 1
}

// keyed_evict_index picks an expired slot when present, otherwise the oldest tat.
@(private)
keyed_evict_index :: proc(kl: ^Keyed_Limiter, now_ns: i64) -> int {
	slots := kl.slots
	oldest := 0
	oldest_tat := slots[0].tat_ns
	for i in 0 ..< len(slots) {
		s := slots[i]
		if s.tat_ns <= now_ns {
			return i
		}
		if s.tat_ns < oldest_tat {
			oldest_tat = s.tat_ns
			oldest = i
		}
	}
	return oldest
}

// keyed_find_empty locates the first unused slot along the probe chain.
@(private)
keyed_find_empty :: proc(kl: ^Keyed_Limiter, home: int) -> int {
	i := home
	for probes := 0; probes < len(kl.slots); probes += 1 {
		if !kl.slots[i].used {
			return i
		}
		i = (i + 1) & kl.mask
	}
	return -1
}

// keyed_insert stores hash and tat into a precomputed unused slot.
@(private)
keyed_insert :: proc(kl: ^Keyed_Limiter, at: int, hash: u64, tat_ns: i64) {
	kl.slots[at] = Slot{hash = hash, tat_ns = tat_ns, used = true}
	kl.count += 1
}

// keyed_sweep_expired removes every slot whose state has fully decayed.
keyed_sweep_expired :: proc(kl: ^Keyed_Limiter, now_ns: i64) -> int {
	if kl == nil || len(kl.slots) == 0 {
		return 0
	}
	removed := 0
	i := 0
	for i < len(kl.slots) {
		s := kl.slots[i]
		if s.used && s.tat_ns <= now_ns {
			slot_remove(kl, i)
			removed += 1
			continue
		}
		i += 1
	}
	return removed
}

// keyed_allow_n admits up to n cells for key, evicting when the table is full.
keyed_allow_n :: proc(kl: ^Keyed_Limiter, key: string, n: u64, now_ns: i64) -> Decision {
	if kl == nil || len(kl.slots) == 0 || !rate_valid(kl.rate) {
		return Decision{}
	}
	hash := hash_key(key)
	home := int(hash & u64(kl.mask))
	found := -1
	empty := -1
	i := home
	for probes := 0; probes < len(kl.slots); probes += 1 {
		s := kl.slots[i]
		if !s.used {
			empty = i
			break
		}
		if s.hash == hash {
			found = i
			break
		}
		i = (i + 1) & kl.mask
	}
	if found >= 0 {
		dec, new_tat := gcra_eval(kl.rate, kl.slots[found].tat_ns, n, now_ns)
		if dec.allowed {
			kl.slots[found].tat_ns = new_tat
		}
		return dec
	}
	dec, new_tat := gcra_eval(kl.rate, 0, n, now_ns)
	if !dec.allowed {
		return dec
	}
	if empty < 0 {
		evict := keyed_evict_index(kl, now_ns)
		slot_remove(kl, evict)
		empty = keyed_find_empty(kl, home)
		if empty < 0 {
			return Decision{}
		}
	}
	keyed_insert(kl, empty, hash, new_tat)
	return dec
}

// keyed_allow admits a single cell for key at now_ns.
keyed_allow :: proc(kl: ^Keyed_Limiter, key: string, now_ns: i64) -> Decision {
	return keyed_allow_n(kl, key, 1, now_ns)
}
