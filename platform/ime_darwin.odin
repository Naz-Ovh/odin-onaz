package platform

import "base:intrinsics"

import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import AppKit "vendor:darwin/AppKit"

// NSTextInputClient IME (A6 contract, mirroring Linux
// text-input-v3 and Windows IMM32): the view subclass
// implements insertText:/setMarkedText:/unmarkText and the
// query methods (<AppKit/NSTextInputClient.h>). As with
// IMM32, delivery order follows ime_plan_for
// (ime_convert.odin): clear old preedit before a commit or
// final clear, commit finished text, then show the new
// preedit. While a composition is active, plain typed text
// arrives only as preedit/commit (keyDown: text is
// suppressed in input_darwin.odin via w.ime_active, exactly
// as Linux/Windows suppress Text_Input while IME owns the
// keys). firstRectForCharacterRange: anchors the IME
// candidate window at window_set_ime_area (physical ->
// AppKit logical, flipped).
//
// Marked text is tracked in fixed per-window buffers (no
// allocation per keystroke), capped at DARWIN_IME_COMP_CAP
// UTF-16 units like Windows composition buffers.

// --- NSTextInputClient IMPs ---------------------------------------

insert_text_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, insert_string: ^NS.String, replacement_range: NS.Range) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_ime_insert_text(state.backend, w, insert_string)
}

set_marked_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, string: AppKit.id, selected_range: NS.Range, replacement_range: NS.Range) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_ime_set_marked(state.backend, w, string, selected_range)
}

unmark_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_ime_unmark(state.backend, w)
}

has_marked_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) -> bool {
	_, w, ok := view_window(self)
	if !ok {
		return false
	}
	return w.ime_active
}

marked_range_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) -> NS.Range {
	_, w, ok := view_window(self)
	if !ok || !w.ime_active {
		return NSNotFoundRange()
	}
	return {0, NS.UInteger(darwin_marked_unit_len(w))}
}

selected_range_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) -> NS.Range {
	_, w, ok := view_window(self)
	if !ok || !w.ime_active {
		return ime_caret_range(w)
	}
	return darwin_marked_selected_range(w)
}

set_selected_range_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, range: NS.Range) {
	// The app owns selection through contract events; the
	// input client asking us to move the caret is dropped
	// (no contract representation), as on Linux/Windows.
}

valid_attrs_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) -> ^NS.Array {
	// No marked-text attributes: return an empty array
	// (NSTextInputClient validAttributesForMarkedText:).
	arr := cast(^NS.Array)msg_send(^NS.Object, cast(^NS.Object)intrinsics.objc_find_class("NSArray"), "alloc")
	if arr == nil {
		return nil
	}
	return cast(^NS.Array)msg_send(^NS.Object, arr, "init")
}

attr_dict_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, marked_range: NS.Range, actual_range: ^NS.Range) -> ^NS.Dictionary {
	return nil
}

first_rect_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, range: NS.Range, actual_range: ^NS.Range) -> NS.Rect {
	_, w, ok := view_window(self)
	if !ok {
		return {}
	}
	context = view_state_of(self).ctx
	return darwin_ime_first_rect(w)
}

character_index_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, point: NS.Point) -> NS.UInteger {
	return 0
}

// NSNotFoundRange returns {NSNotFound, 0}
NSNotFoundRange :: proc "contextless" () -> NS.Range {
	return {NS.UInteger(0x7FFF_FFFF_FFFF_FFFF), 0}
}

// darwin_register_ime_methods installs the
// NSTextInputClient IMPs on the view subclass. Called from
// darwin_register_view_class.
@(private)
darwin_register_ime_methods :: proc(cls: ObjC.Class) {
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("insertText:replacementRange:"), cast(ObjC.IMP)cast(rawptr)insert_text_imp, "v@:@@"+RANGE_ENCODING)
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("setMarkedText:selectedRange:replacementRange:"), cast(ObjC.IMP)cast(rawptr)set_marked_imp, "v@:@@"+RANGE_ENCODING+RANGE_ENCODING)
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("unmarkText"), cast(ObjC.IMP)cast(rawptr)unmark_imp, "v@:")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("hasMarkedText"), cast(ObjC.IMP)cast(rawptr)has_marked_imp, "B@:")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("markedRange"), cast(ObjC.IMP)cast(rawptr)marked_range_imp, RANGE_ENCODING+"@:")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("selectedRange"), cast(ObjC.IMP)cast(rawptr)selected_range_imp, RANGE_ENCODING+"@:")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("setSelectedRange:"), cast(ObjC.IMP)cast(rawptr)set_selected_range_imp, "v@:"+RANGE_ENCODING)
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("validAttributesForMarkedText"), cast(ObjC.IMP)cast(rawptr)valid_attrs_imp, "@@:")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("attributeDictForMarkedText:"), cast(ObjC.IMP)cast(rawptr)attr_dict_imp, "@@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("firstRectForCharacterRange:actualRange:"), cast(ObjC.IMP)cast(rawptr)first_rect_imp, RECT_ENCODING+"@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("characterIndexForInsertionAtPoint:"), cast(ObjC.IMP)cast(rawptr)character_index_imp, "Q@:"+POINT_ENCODING)
}

// --- shared IME state helpers ---------------------------------------

// darwin_marked_unit_len is the current preedit length in
// UTF-16 units (ime_comp_buf holds it; 0 when inactive).
@(private, require_results)
darwin_marked_unit_len :: proc "contextless" (w: ^Darwin_Window) -> int {
	n := 0
	for n < DARWIN_IME_COMP_CAP && w.ime_comp_buf[n] != 0 {
		n += 1
	}
	return n
}

// ime_caret_range is the NSRange at the IME caret rect
// (unit 0; the app owns real selection via events).
@(private, require_results)
ime_caret_range :: proc "contextless" (w: ^Darwin_Window) -> NS.Range {
	_ = w
	return {0, 0}
}

// darwin_marked_selected_range reports the caret inside
// the marked text: the composition cursor is tracked on
// the window as ime_comp_cursor (units into the preedit).
@(private, require_results)
darwin_marked_selected_range :: proc "contextless" (w: ^Darwin_Window) -> NS.Range {
	return {NS.UInteger(darwin_ime_comp_cursor(w)), 0}
}

// darwin_ime_comp_cursor reads the stored unit cursor
// (clamped to the marked length).
@(private, require_results)
darwin_ime_comp_cursor :: proc "contextless" (w: ^Darwin_Window) -> int {
	cur := w.ime_cursor_units
	if cur < 0 {
		cur = 0
	}
	if cur > darwin_marked_unit_len(w) {
		cur = darwin_marked_unit_len(w)
	}
	return cur
}

// darwin_ime_first_rect converts the IME caret rect
// (physical, top-left) to an AppKit screen rect for
// firstRectForCharacterRange: (view-local rect the window
// converts; AppKit expects the rect in window coordinates
// of the text input client). Falls back to a 1x1 caret at
// the origin when no area was set.
@(private, require_results)
darwin_ime_first_rect :: proc "contextless" (w: ^Darwin_Window) -> NS.Rect {
	f := w.factor
	if !(f >= 0.5) {
		f = 1.0
	}
	x := f64(w.ime_rect.x) / f
	y := appkit_y_for_physical(w.ime_rect.y + w.ime_rect.h, w.logical_h, f)
	width := f64(max(w.ime_rect.w, 1)) / f
	height := f64(max(w.ime_rect.h, 1)) / f
	if w.ime_rect.w <= 0 {
		width = 1
	}
	if w.ime_rect.h <= 0 {
		height = 1
	}
	return NS.Rect{{x, y}, {width, height}}
}

// --- event delivery -------------------------------------------------

// darwin_ime_insert_text handles insertText:replacementRange:
// (finished text, no marks): commit, clearing any shown
// preedit first (ime_plan_for with end_composition=false
// and no new preedit clears + commits).
@(private)
darwin_ime_insert_text :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, insert_string: ^NS.String) {
	if w == nil || w.destroying || insert_string == nil {
		return
	}
	length := nsstring_byte_len(insert_string)
	if length <= 0 {
		return
	}
	text := scratch_nsstring_darwin(b, insert_string)
	if len(text) == 0 {
		return
	}
	plan := ime_plan_for(w.ime_preedit_applied, true, false, false)
	ime_deliver_darwin(b, w, plan, nil, 0, text, true)
	w.ime_active = false
	w.ime_preedit_applied = false
	darwin_clear_marked(w)
}

// darwin_ime_set_marked handles setMarkedText: (the new
// preedit; selectedRange locates the caret in UTF-16
// units). An empty marked string is treated like
// unmarkText (clear).
@(private)
darwin_ime_set_marked :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, string: AppKit.id, selected_range: NS.Range) {
	if w == nil || w.destroying {
		return
	}
	units := darwin_string_to_utf16(string, w.ime_comp_buf[:])
	if units == 0 {
		darwin_ime_unmark(b, w)
		return
	}
	w.ime_cursor_units = int(selected_range.location)
	w.ime_active = true
	text := scratch_utf16_darwin(b, w.ime_comp_buf[:units])
	if len(text) == 0 {
		return
	}
	plan := ime_plan_for(w.ime_preedit_applied, false, true, false)
	ime_deliver_darwin(b, w, plan, w.ime_comp_buf[:units], w.ime_cursor_units, "", false)
}

// darwin_ime_unmark handles unmarkText: the composition
// ends. Any pending commit arrives via a following
// insertText: (AppKit delivers it before unmark when the
// IME commits); here we only clear the shown preedit.
@(private)
darwin_ime_unmark :: proc(b: ^Darwin_Backend, w: ^Darwin_Window) {
	if w == nil || w.destroying {
		return
	}
	plan := ime_plan_for(w.ime_preedit_applied, false, false, true)
	ime_deliver_darwin(b, w, plan, nil, 0, "", false)
	w.ime_active = false
	w.ime_preedit_applied = false
	darwin_clear_marked(w)
}

// darwin_clear_marked zeroes the composition buffers.
@(private)
darwin_clear_marked :: proc "contextless" (w: ^Darwin_Window) {
	for i in 0 ..< DARWIN_IME_COMP_CAP {
		w.ime_comp_buf[i] = 0
		w.ime_result_buf[i] = 0
	}
	w.ime_cursor_units = 0
}

// darwin_string_to_utf16 copies an NSString (or
// NSAttributedString, whose -string is used) into dst as
// UTF-16 units. Returns units written.
@(private, require_results)
darwin_string_to_utf16 :: proc "contextless" (string: AppKit.id, dst: []u16) -> int {
	if string == nil || len(dst) == 0 {
		return 0
	}
	// NSAttributedString: -string forwards to its text.
	s := msg_send(^NS.String, cast(^NS.Object)string, "string")
	if s == nil {
		s = cast(^NS.String)string
	}
	n_units := int(msg_send(NS.Integer, s, "length"))
	if n_units <= 0 {
		return 0
	}
	take := min(n_units, len(dst))
	chars := dst[:take]
	// -getCharacters:range: fills a UniChar buffer.
	msg_send(nil, s, "getCharacters:range:", rawptr(raw_data(chars)), NS.Range{0, NS.UInteger(take)})
	return take
}

// ime_deliver_darwin applies one Ime_Plan (ime_convert.odin)
// to contract events, mirroring the Windows ime_deliver:
// clear old preedit, commit finished text, then show the
// new preedit. commit_text/preedit_units are already
// decoded (text into scratch; units converted there too).
@(private)
ime_deliver_darwin :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, plan: Ime_Plan, preedit_units: []u16, unit_cursor: int, commit_text: string, has_commit_text: bool) {
	if plan.clear_preedit {
		_ = queue_push_darwin(b, Event(Ime_Preedit{window = w.handle, text = "", cursor_begin = -1, cursor_end = -1}))
		w.ime_preedit_applied = false
	}
	if has_commit_text && len(commit_text) > 0 {
		_ = queue_push_darwin(b, Event(Ime_Commit{window = w.handle, text = commit_text}))
	}
	if plan.has_preedit && len(preedit_units) > 0 {
		text := scratch_utf16_darwin(b, preedit_units)
		if len(text) > 0 {
			cb, ce := composition_cursor_byte_offsets(preedit_units, unit_cursor)
			if cb > i32(len(text)) {
				cb = i32(len(text))
			}
			if ce > i32(len(text)) {
				ce = i32(len(text))
			}
			if ce < cb {
				ce = cb
			}
			_ = queue_push_darwin(b, Event(Ime_Preedit{
				window = w.handle,
				text = text,
				cursor_begin = cb,
				cursor_end = ce,
			}))
			w.ime_preedit_applied = true
		}
	}
}

// window_set_text_input records whether the window wants
// NSTextInputClient IME while it holds text focus
// (mirrors the other backends): enabling makes the view
// accept text input (it always accepts first responder;
// the want gates plain-key text suppression via
// ime_active tracking in darwin_key_event). Disabling
// clears preedit tracking; an in-flight composition still
// finishes through its normal commit path.
@(require_results)
window_set_text_input :: proc(p: ^Platform, h: Window_Handle, enabled: bool) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	w.want_text_input = enabled
	if enabled {
		return nil
	}
	w.ime_preedit_applied = false
	return nil
}

// window_set_ime_area records the physical-pixel IME caret
// area. firstRectForCharacterRange: converts it on demand
// (darwin_ime_first_rect), so a change mid-composition
// takes effect at the next candidate-window query.
@(require_results)
window_set_ime_area :: proc(p: ^Platform, h: Window_Handle, rect: Rect) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_rect(rect); err != nil {
		return err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	b.windows[idx].ime_rect = rect
	return nil
}
