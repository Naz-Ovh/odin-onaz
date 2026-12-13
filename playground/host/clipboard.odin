// Host clipboard (PF2): the playground text fields use the real
// platform clipboard (Wayland selection on Linux, CF_UNICODETEXT
// on Windows) instead of the inspector in-memory buffer whenever
// the host window is open. The inspector keeps its in-memory
// clipboard for headless snapshots and tests, which never attach
// this iface (see inspector.attach_clipboard). A zero or closed
// host reports failure, so copy/cut/paste degrade to no-ops
// exactly like a ui context without a clipboard.
package host

import plat "onaz:platform"
import "onaz:ui"

host_clip_get :: proc(ctx: rawptr, buf: []u8) -> (int, bool) {
	h := cast(^Host)ctx
	if !host_valid(h) || len(buf) == 0 {
		return 0, false
	}
	n, err := plat.clipboard_get(h.platform, h.window, buf)
	if err != nil {
		return 0, false
	}
	return n, true
}

host_clip_set :: proc(ctx: rawptr, text: string) -> bool {
	h := cast(^Host)ctx
	if !host_valid(h) {
		return false
	}
	return plat.clipboard_set(h.platform, h.window, text) == nil
}

// clipboard_iface returns the ui.Clipboard_Iface backed by this
// host window. h must outlive every use of the iface.
clipboard_iface :: proc(h: ^Host) -> ui.Clipboard_Iface {
	return ui.Clipboard_Iface{ctx = h, get = host_clip_get, set = host_clip_set}
}
