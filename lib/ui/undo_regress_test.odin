#+build !js
// Regression: many words through a small history (8 slots) keep
// recording (oldest evicted), each Ctrl+Z removes one "word ", and
// Ctrl+Y walks every undone step back in order.
package ui

import "core:strings"
import "core:testing"

@(test)
test_undo_many_words_then_full_redo :: proc(t: ^testing.T) {
	u: U2_Rig
	ctx := u2_rig_make(t, &u)
	defer u2_free(&u)
	testing.expect(t, frame_begin(ctx, rig_canvas(u.r), 200, 200, 1000) == nil)
	column(ctx, {id = "root", pad = 8})
	field_buf: [128]u8
	field := strings.builder_from_bytes(field_buf[:])
	_ = text_field(ctx, &field, {id = "f"})
	end(ctx)
	cm, fe := frame_end(ctx)
	testing.expect(t, cm && fe == nil)
	if context_needs_ack(ctx) {
		_ = context_present_ack(ctx, true)
	}
	idx := find_id(ctx, "f")
	testing.expect(t, idx >= 0, "field exists")
	_ = u2_key(t, ctx, .Tab)
	n := &ctx.nodes[idx]
	words := [?]string{"aa", "bb", "cc", "dd", "ee", "ff", "gg", "hh", "ii", "jj", "kk", "ll"}
	states: [len(words) + 1]string
	b := strings.builder_make(context.temp_allocator)
	states[0] = ""
	for w, i in words {
		for c in w {
			buf: [4]u8
			buf[0] = u8(c)
			_ = u2_text(t, ctx, string(buf[:1]))
		}
		_ = u2_text(t, ctx, " ")
		strings.write_string(&b, w)
		strings.write_string(&b, " ")
		states[i + 1] = strings.clone(strings.to_string(b), context.temp_allocator)
	}
	full := states[len(words)]
	testing.expect_value(t, committed_text(ctx, n), full)
	// 8 slots: the newest 8 steps are undoable, one word at a time.
	for k in 1 ..= len(u.snaps) {
		testing.expect(t, u2_key(t, ctx, .Z, {.Ctrl}), "ctrl+z handled")
		testing.expect_value(t, committed_text(ctx, n), states[len(words) - k])
	}
	// Redo walks all of them back.
	for k in 1 ..= len(u.snaps) {
		testing.expect(t, u2_key(t, ctx, .Y, {.Ctrl}), "ctrl+y handled")
		testing.expect_value(t, committed_text(ctx, n), states[len(words) - len(u.snaps) + k])
	}
	testing.expect_value(t, committed_text(ctx, n), full)
	// A new edit after undo drops the redo stack.
	_ = u2_key(t, ctx, .Z, {.Ctrl})
	_ = u2_text(t, ctx, "z")
	testing.expect(t, !undo_redo(ctx, n), "redo cleared by new edit")
	free_all(context.temp_allocator)
}
