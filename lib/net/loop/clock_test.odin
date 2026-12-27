package loop

import "core:testing"
import "core:time"

@(test)
test_now_ns_never_goes_back_and_moves :: proc(t: ^testing.T) {
	when ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin {
		first := now_ns()
		last := first
		for _ in 0 ..< 1000 {
			next := now_ns()
			testing.expect(t, next >= last, "the clock went back")
			last = next
		}
		time.sleep(2 * time.Millisecond)
		testing.expect(t, now_ns() - first >= i64(time.Millisecond), "the clock did not move")
	}
}
