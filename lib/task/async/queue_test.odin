package async

import "core:sync"
import "core:testing"

@(private = "file")
child_hit :: proc(p: ^int) {
	yield()
	_ = sync.atomic_add(p, 1)
}

@(private = "file")
overflow_parent :: proc(p: ^int) {
	handles := make([]Task(None), 10_000, context.allocator)
	defer delete(handles)
	for i in 0 ..< 10_000 {
		handles[i] = async(child_hit, p)
	}
	for h in handles {
		await(h)
	}
}

test_ring_overflow_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 4}))
	hits: int
	await(async(overflow_parent, &hits))
	testing.expect_value(t, sync.atomic_load(&hits), 10_000)
}

@(test)
test_ring_overflow :: proc(t: ^testing.T) {
	serial_run(t, test_ring_overflow_body)
}
