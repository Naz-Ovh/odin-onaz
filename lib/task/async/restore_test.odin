package async

import "core:testing"
import "core:time"

// shrink_locals checks stack contents after each long sleep.
shrink_locals :: proc() -> bool {
	values: [512]int
	for i in 0 ..< len(values) {
		values[i] = i * 17 + 3
	}
	for _ in 0 ..< 3 {
		sleep(5 * time.Millisecond)
		for i in 0 ..< len(values) {
			if values[i] != i * 17 + 3 {
				return false
			}
		}
	}
	return true
}

// test_restore_locals_body exercises repeated shrink and restore on one task.
test_restore_locals_body :: proc(t: ^testing.T) {
	defer stop()
	testing.expect(t, start(Options{workers = 1, shrink_after = time.Millisecond}))
	testing.expect(t, await(async(shrink_locals)))
}

@(test)
test_restore_locals :: proc(t: ^testing.T) {
	serial_run(t, test_restore_locals_body)
}
