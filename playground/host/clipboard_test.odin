// PF2 host clipboard: a zero/closed host degrades to no-op
// (false) exactly like a ui context without a clipboard, and
// clipboard_iface carries the host pointer through. The live
// Wayland round-trip is covered by onaz:platform tests.
package host

import "core:testing"

@(test)
test_host_clipboard_zero_host_noop :: proc(t: ^testing.T) {
	h: Host
	iface := clipboard_iface(&h)
	testing.expect(t, iface.get != nil && iface.set != nil, "iface procs bound")
	buf: [16]u8
	n, ok := iface.get(iface.ctx, buf[:])
	testing.expect(t, n == 0 && !ok, "zero host get fails closed")
	testing.expect(t, !iface.set(iface.ctx, "hello"), "zero host set fails closed")
	iface_nil := clipboard_iface(nil)
	n2, ok2 := iface_nil.get(iface_nil.ctx, buf[:])
	testing.expect(t, n2 == 0 && !ok2, "nil host get fails closed")
	testing.expect(t, !iface_nil.set(iface_nil.ctx, "hello"), "nil host set fails closed")
}
