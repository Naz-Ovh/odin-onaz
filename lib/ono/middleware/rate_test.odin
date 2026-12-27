package middleware

import "core:testing"
import vmem "core:mem/virtual"

@(test)
test_rate_shards_are_separate_cache_lines :: proc(t: ^testing.T) {
	arena: vmem.Arena
	if !testing.expect(t, vmem.arena_init_growing(&arena, 64 * 1024) == nil, "arena init") {
		return
	}
	defer vmem.arena_destroy(&arena)
	env := Prepare_Env{allocator = vmem.arena_allocator(&arena)}
	prepared := rate_prepare(Rate{limit = 10, max_keys = 160}, &env)
	data := (^Rate_Data)(prepared.data)
	if !testing.expect(t, data != nil, "rate data") {
		return
	}
	testing.expect_value(t, len(data.shards), RATE_SHARDS)
	for shard, i in data.shards {
		testing.expect_value(t, uintptr(shard) % 64, uintptr(0))
		if i > 0 {
			diff := int(uintptr(shard)) - int(uintptr(data.shards[i - 1]))
			if diff < 0 {
				diff = -diff
			}
			testing.expect(t, diff >= 64, "two shards share a cache line")
		}
	}
}
