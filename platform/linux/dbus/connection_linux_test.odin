#+build linux
package dbus

import "core:strings"
import "core:testing"

@(test)
test_enqueue_oversize_body_rejected :: proc(t: ^testing.T) {
	c: Connection
	body := make([]u8, POOL_CAP + 16, context.temp_allocator)
	testing.expect(t, !enqueue_copy(&c, Message{body = body}), "body larger than pool rejected")
	testing.expect_value(t, c.q_count, 0)
}

@(test)
test_close_frees_unique_name :: proc(t: ^testing.T) {
	c: Connection
	c.allocator = context.allocator
	name, cerr := strings.clone(":1.42", context.allocator)
	testing.expect(t, cerr == nil, "clone unique name")
	c.unique_name = name
	close(&c)
	testing.expect_value(t, len(c.unique_name), 0)
}
