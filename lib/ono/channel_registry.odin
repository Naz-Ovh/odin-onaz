package ono

import "core:container/queue"
import "core:mem"
import "core:sync"

// LIVE_MAX_CHANNELS limits the channels of one app that exist at the same time.
LIVE_MAX_CHANNELS :: 1 << 20

// LIVE_DESTROYED_KEEP is how many destroyed channel records stay unused, so that a late call on a
// destroyed channel does nothing. Older records are used again.
LIVE_DESTROYED_KEEP :: 1024

// Channel_Registry holds every channel record of an app until app_destroy. Their number never
// passes the most channels that existed at one time plus LIVE_DESTROYED_KEEP.
@(private)
Channel_Registry :: struct {
	mu:        sync.Mutex,
	records:   [dynamic]^Channel,
	destroyed: queue.Queue(^Channel), // The oldest first.
	allocator: mem.Allocator,
}

// channel_registry_make makes the empty registry of a new app.
@(private)
channel_registry_make :: proc(allocator: mem.Allocator) -> ^Channel_Registry {
	registry, err := new(Channel_Registry, allocator)
	if err != nil {
		return nil
	}
	registry.allocator = allocator
	registry.records = make([dynamic]^Channel, 0, 0, allocator)
	// No capacity: nothing is allocated, so it cannot fail.
	_ = queue.init(&registry.destroyed, 0, allocator)
	return registry
}

// channel_record gives an unused record: an old destroyed one, or a new one.
@(private, require_results)
channel_record :: proc(registry: ^Channel_Registry) -> ^Channel {
	sync.mutex_lock(&registry.mu)
	defer sync.mutex_unlock(&registry.mu)
	if len(registry.records) - queue.len(registry.destroyed) >= LIVE_MAX_CHANNELS {
		return nil
	}
	if queue.len(registry.destroyed) > LIVE_DESTROYED_KEEP {
		return queue.pop_front(&registry.destroyed)
	}
	ch, err := new(Channel, registry.allocator)
	if err != nil {
		return nil
	}
	ch.registry, ch.allocator = registry, registry.allocator
	if _, aerr := append(&registry.records, ch); aerr != nil {
		free(ch, registry.allocator)
		return nil
	}
	return ch
}

// channel_retire takes back the record of a destroyed channel. The caller does not touch it again.
@(private)
channel_retire :: proc(ch: ^Channel) {
	registry := ch.registry
	sync.mutex_lock(&registry.mu)
	defer sync.mutex_unlock(&registry.mu)
	// Without memory the record is only never used again.
	_, _ = queue.push_back(&registry.destroyed, ch)
}

// channel_registry_free releases the records and the registry, after every channel is destroyed.
@(private)
channel_registry_free :: proc(registry: ^Channel_Registry) {
	for ch in registry.records {
		free(ch, registry.allocator)
	}
	delete(registry.records)
	queue.destroy(&registry.destroyed)
	free(registry, registry.allocator)
}
