// The single-line text field, and how every text input shares the
// caller's strings.Builder: ui writes the builder only on a frame
// with an edit, and else shows what the builder holds.
package ui

import "base:runtime"
import "core:mem"
import "core:strings"

Text_Field_Opts :: struct {
	using common: Common_Opts,
	required:     bool,
	password:     bool,
	read_only:    bool,
	invalid:      bool,
	placeholder:  string,
	icon:         Icon_Ref, // leading adornment (16 logical px plus the theme gap); nil reserves nothing
}

// pack_buffer copies a buffer's bytes into the staging segment.
pack_buffer :: proc(ctx: ^Context, n: ^Node, bytes: string) -> Error {
	if len(bytes) == 0 {
		n.s_edit_start = i32(ctx.stage_high) // context_init bounds the halves
		n.s_edit_len = 0
		return nil
	}
	start, err := pack_bytes(ctx, transmute([]u8)bytes)
	if err != nil {
		return latch(ctx, err)
	}
	n.s_edit_start = i32(start)
	n.s_edit_len = i32(len(bytes))
	return nil
}

// builder_limit is the node form of the bytes b can hold: the capacity
// of a fixed buffer plus one, or 0 for a builder that grows.
builder_limit :: #force_inline proc(b: ^strings.Builder) -> i32 {
	p := b.buf.allocator.procedure
	if p != runtime.nil_allocator_proc && p != mem.nil_allocator_proc {
		return 0
	}
	return i32(min(cap(b.buf), int(max(i32)) - 1)) + 1
}

// text_room is the most bytes n's text may hold; edits never pass it.
text_room :: #force_inline proc(n: ^Node) -> int {
	return int(n.c_limit) - 1 if n.c_limit > 0 else max(int)
}

// whole_prefix is the longest prefix of s within n bytes that does not
// split a character.
whole_prefix :: proc(s: string, n: int) -> string {
	if len(s) <= n {
		return s
	}
	k := max(n, 0)
	for k > 0 && s[k] & 0xc0 == 0x80 {
		k -= 1
	}
	return s[:k]
}

// builder_replace sets b to s. A builder that cannot take all of s is
// left as it is, and the result is false.
builder_replace :: proc(b: ^strings.Builder, s: string) -> (whole: bool) {
	if len(s) > cap(b.buf) {
		if reserve(&b.buf, max(len(s), 2 * cap(b.buf))) != nil && reserve(&b.buf, len(s)) != nil {
			return false
		}
	}
	strings.builder_reset(b)
	strings.write_string(b, s)
	return true
}

// stage_input stages the text an input shows. A pending edit wins
// and is written to the builder; a rolled-back frame keeps it
// pending, so the retry writes the same text.
@(require_results)
stage_input :: proc(ctx: ^Context, n: ^Node, text: ^strings.Builder) -> (edited: bool, err: Error) {
	committed := committed_text(ctx, n)
	n.ext_set = false
	n.s_limit = builder_limit(text)
	if !n.staged_new && n.pending_text && builder_replace(text, committed) {
		ctx.redraw_due = true
		return true, pack_buffer(ctx, n, committed)
	}
	value := strings.to_string(text^)
	n.ext_set = !n.staged_new && value != committed
	return false, pack_buffer(ctx, n, value)
}

// stage_placeholder stages a text input's placeholder.
@(require_results)
stage_placeholder :: proc(ctx: ^Context, n: ^Node, placeholder: string) -> Error {
	ph, err := pack_string(ctx, placeholder)
	if err != nil {
		return latch(ctx, err)
	}
	if ph != n.c_ph {
		n.prop_changed = true
	}
	n.s_ph = ph
	return nil
}

// text_field is a single-line editor over the caller's builder.
text_field :: proc(ctx: ^Context, text: ^strings.Builder, opts := Text_Field_Opts{}, loc := #caller_location) -> (changed: bool) {
	if text == nil {
		latch_at(ctx, Ui_Error.Bad_Input, loc)
		return false
	}
	_, n := stage_leaf(ctx, opts.common, .Text_Field, "", loc, true)
	if n == nil {
		return false
	}
	if opts.icon != n.c_icon_ref {
		n.prop_changed = true
	}
	n.s_icon_ref = opts.icon
	if opts.password != n.c_password || opts.read_only != n.c_read_only || opts.invalid != n.c_invalid {
		n.prop_changed = true
	}
	n.s_password = opts.password
	n.s_read_only = opts.read_only
	n.s_invalid = opts.invalid
	if failed(ctx, stage_placeholder(ctx, n, opts.placeholder), loc) {
		return false
	}
	edited, err := stage_input(ctx, n, text)
	if failed(ctx, err, loc) {
		return false
	}
	return edited
}
