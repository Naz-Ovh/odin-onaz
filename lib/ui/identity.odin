// Node identity: the u64 key of a primitive, made from its call
// location or from an explicit string id. A node is (parent, key,
// kind); equal ones are told apart by call order.
package ui

import "base:runtime"
import "onaz:ui/motion"

// All locations are equal without line numbers, so identity would be lost.
#assert(#line > 0, "onaz:ui needs call locations: build without -source-code-locations:none")

// Common_Opts is the head of every *_Opts. Zero means default.
Common_Opts :: struct {
	id:          string, // replaces the call location as identity
	key:         int,    // tells items of one call site apart when they move
	grow:        i32,
	align:       Align,
	hidden:      bool,
	disabled:    bool,
	name:        string, // accessible name
	description: string, // accessible description
	motion:      motion.Motion, // zero = the theme's speed and curve
	style:       Style,
}

// Odd 64-bit multipliers that spread the parts of a key.
KEY_MIX_LINE :: u64(0x9e37_79b9_7f4a_7c15)
KEY_MIX_SITE :: u64(0xbf58_476d_1ce4_e5b9)
KEY_MIX_USER :: u64(0x94d0_49bb_1331_11eb)

// key_of_location mixes a call site. The file path's address stands
// for the file: its text is never read.
@(require_results)
key_of_location :: #force_inline proc "contextless" (#by_ptr loc: runtime.Source_Code_Location) -> u64 {
	at := u64(u32(loc.line)) << 32 | u64(u32(loc.column))
	h := (u64(uintptr(raw_data(loc.file_path))) ~ (at * KEY_MIX_LINE)) * KEY_MIX_SITE
	return h ~ (h >> 32)
}

// key_of_id hashes an explicit id's bytes (FNV-1a 64).
@(require_results)
key_of_id :: proc "contextless" (id: string) -> u64 {
	h: u64 = 14695981039346656037
	for i in 0 ..< len(id) {
		h = (h ~ u64(id[i])) * 1099511628211
	}
	return h
}

// latch_at is latch for a failure whose call site is known.
latch_at :: proc(ctx: ^Context, err: Error, #by_ptr loc: runtime.Source_Code_Location) {
	if ctx.latched == nil {
		ctx.latched = err
		ctx.latched_loc = loc
	}
}

// note_error_location records loc for an error latched by the running
// primitive. Call it only when nothing was latched as that one began.
note_error_location :: proc(ctx: ^Context, #by_ptr loc: runtime.Source_Code_Location) {
	ctx.latched_loc = loc
}

// context_error_location is where the first error of the last frame
// happened; zero when it has no call site.
@(require_results)
context_error_location :: proc(ctx: ^Context) -> runtime.Source_Code_Location {
	if ctx == nil {
		return {}
	}
	return ctx.latched_loc
}

// last_click is the button and click count of the click that the last
// primitive to report clicked returned: button 1 is primary, 3 right
// and 0 Enter or Space; clicks is 1 single, 2 double. Both are 0 when
// nothing of this frame was clicked.
@(require_results)
last_click :: proc(ctx: ^Context) -> (button: i32, clicks: i32) {
	if ctx == nil || !ctx.in_frame || ctx.clicked_idx <= 0 {
		return 0, 0
	}
	return pending_click(&ctx.nodes[ctx.clicked_idx])
}

// last_handle names the last primitive built this frame; the zero
// handle when there is none.
@(require_results)
last_handle :: proc(ctx: ^Context) -> Node_Handle {
	if ctx == nil || ctx.built_idx <= 0 {
		return {}
	}
	return handle_of(ctx, ctx.built_idx)
}

// resolve_at finds or creates the staged node of the calling
// primitive under the current parent. The node is nil after an
// error, this call's or an earlier one of the frame.
@(require_results)
resolve_at :: proc(ctx: ^Context, #by_ptr common: Common_Opts, kind: Kind, #by_ptr loc: runtime.Source_Code_Location) -> (i32, ^Node) {
	if !ctx.in_frame || ctx.latched != nil {
		latch_at(ctx, Ui_Error.Frame_Order, loc)
		return -1, nil
	}
	explicit := len(common.id) > 0
	key := key_of_id(common.id) if explicit else key_of_location(loc)
	key += u64(common.key) * KEY_MIX_USER
	parent := stack_parent(ctx)
	p := &ctx.nodes[parent]
	idx, n := lookup_cursor(ctx, p)
	if n != nil && n.key == key && n.kind == kind && n.seen != ctx.frame_stamp {
		p.lookup_scan = n.c_next
		claim_node(ctx, p, n, idx, parent, kind)
	} else {
		idx, n = claim_off_cursor(ctx, p, parent, kind, key)
		if n == nil {
			note_error_location(ctx, loc)
			return -1, nil
		}
	}
	if explicit {
		packed, perr := pack_string(ctx, common.id)
		if perr != nil {
			latch_at(ctx, perr, loc)
			return -1, nil
		}
		n.s_id = packed
	}
	if common.motion != {} {
		at, merr := pack_motion(ctx, common.motion)
		if merr != nil {
			latch_at(ctx, merr, loc)
			return -1, nil
		}
		n.s_motion = at
	}
	ctx.built_idx = idx
	return idx, n
}

// pack_motion copies a set motion into the staging half, so that only
// a node which sets one pays for it. Returns its offset plus one.
@(require_results)
pack_motion :: proc(ctx: ^Context, m: motion.Motion) -> (u32, Error) {
	value := m
	// The bytes of a local value: size and lifetime match the copy.
	at, err := pack_bytes(ctx, (cast([^]u8)&value)[:size_of(value)])
	if err != nil {
		return 0, err
	}
	return u32(at) + 1, nil
}

// committed_motion reads back the motion of a node whose c_motion is
// set; zero when the offset does not fit the half.
@(require_results)
committed_motion :: proc(ctx: ^Context, n: ^Node) -> (m: motion.Motion) {
	half := committed_half(ctx)
	at := int(n.c_motion) - 1
	if at < 0 || at > len(half) - size_of(m) {
		return
	}
	// Copied byte by byte, so the half's alignment does not matter.
	copy((cast([^]u8)&m)[:size_of(m)], half[at:])
	return
}
