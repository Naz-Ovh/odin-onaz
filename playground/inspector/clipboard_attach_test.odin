// PF2 clipboard attach: after attach_clipboard the text
// field copy/cut/paste run through the attached iface (the
// real host clipboard in the playground window), not the
// in-memory polish buffer. Shared rig from inspector_test.odin.
package inspector

import "core:testing"
import ui "onaz:ui"

attach_clip_state :: struct {
	buf: [256]u8,
	len: int,
}

attach_clip_get :: proc(ctx: rawptr, buf: []u8) -> (int, bool) {
	c := cast(^attach_clip_state)ctx
	n := min(c.len, len(buf))
	copy(buf, c.buf[:n])
	return n, true
}

attach_clip_set :: proc(ctx: rawptr, text: string) -> bool {
	c := cast(^attach_clip_state)ctx
	c.len = min(len(text), len(c.buf))
	copy(c.buf[:c.len], transmute([]u8)text)
	return true
}

@(test)
test_attach_clipboard_routes_text_field :: proc(t: ^testing.T) {
	r := rig_make(t, "text-field")
	defer rig_free(r)
	clip := attach_clip_state{}
	pump(t, r)
	original := text_value_of(r.s)
	attach_clipboard(r.s, ui.Clipboard_Iface{ctx = &clip, get = attach_clip_get, set = attach_clip_set})
	click_id(t, r, "spec-text")
	key_ctrl(t, r, .A)
	key_ctrl(t, r, .C)
	testing.expect(t, clip.len == len(original), "copy goes to the attached clipboard")
	testing.expect(t, string(clip.buf[:clip.len]) == original, "attached clipboard holds the field text")
	testing.expect(t, r.s.polish.clip_len == 0, "in-memory clipboard untouched after attach")
	key_ctrl(t, r, .X)
	testing.expect(t, text_value_of(r.s) == "", "cut empties the field")
	attach_clip_set(&clip, "pasted!")
	key_ctrl(t, r, .V)
	testing.expect(t, text_value_of(r.s) == "pasted!", "paste reads the attached clipboard")
}

@(test)
test_painted_damage_after_draw :: proc(t: ^testing.T) {
	r := rig_make(t, "text-field")
	defer rig_free(r)
	// Draw without ack: painted_damage is valid between draw
	// and ack (pump() acks, which clears the damage by design).
	_, ok := draw(r.s, rig_canvas(r))
	testing.expect(t, ok, "draw succeeds")
	rects := painted_damage(r.s)
	testing.expect(t, len(rects) >= 1, "painted frame reports damage for present")
	ack(r.s, true)
	testing.expect(t, len(painted_damage(r.s)) == 0, "ack clears the painted damage")
	testing.expect(t, painted_damage(nil) == nil, "nil state reports no damage")
}
