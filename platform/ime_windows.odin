#+build windows
package platform

import win "core:sys/windows"

// IMM32 IME (W4): WM_IME_STARTCOMPOSITION / WM_IME_COMPOSITION /
// WM_IME_ENDCOMPOSITION translated into the A1 preedit/commit
// contract, mirroring the Linux text-input-v3 delivery order
// in ime_linux.odin (ime_apply_done): clear the old preedit
// before a commit or final clear, commit finished text, then
// show the new preedit. Composition text comes from
// ImmGetCompositionStringW (GCS_COMPSTR for the in-progress
// preedit, GCS_RESULTSTR for finished text, GCS_CURSORPOS for
// the caret); the candidate window is anchored at the app's
// caret rect (window_set_ime_area, physical client pixels)
// through ImmSetCompositionWindow/ImmSetCandidateWindow.
//
// While a composition is active on a window its WM_CHAR text
// is suppressed (the IME owns the keystrokes and delivers the
// result as Ime_Commit), exactly as Linux suppresses Text_Input
// while IME is enabled; see handle_char in wndproc_windows.odin.
// Plain typing outside a composition still arrives as
// Text_Input, including the Win+. emoji panel, which posts
// WM_CHAR surrogate pairs (char_feed joins them) and never
// starts a composition. WM_UNICHAR (TSF/Unicode-complete
// paths) is handled like WM_CHAR.
//
// Buffers are fixed per window and reused: no allocation per
// keystroke. Composition strings are capped at
// WIN_IME_COMP_CAP UTF-16 code units.

@(private, require_results)
ime_ensure_positioned :: proc "contextless" (w: ^Windows_Window) -> bool {
	if w.ime_rect.w <= 0 || w.ime_rect.h <= 0 {
		return true
	}
	himc := ImmGetContext(w.hwnd)
	if himc == nil {
		return false
	}
	defer _ = ImmReleaseContext(w.hwnd, himc)
	comp: COMPOSITIONFORM
	comp.dwStyle = CFS_POINT | CFS_FORCE_POSITION
	comp.ptCurrentPos.x = win.LONG(w.ime_rect.x)
	comp.ptCurrentPos.y = win.LONG(w.ime_rect.y)
	comp.rcArea.left = win.LONG(w.ime_rect.x)
	comp.rcArea.top = win.LONG(w.ime_rect.y)
	comp.rcArea.right = win.LONG(w.ime_rect.x + w.ime_rect.w)
	comp.rcArea.bottom = win.LONG(w.ime_rect.y + w.ime_rect.h)
	_ = ImmSetCompositionWindow(himc, &comp)
	cand: CANDIDATEFORM
	cand.dwIndex = 0
	cand.dwStyle = CFS_CANDIDATEPOS | CFS_FORCE_POSITION
	cand.ptCurrentPos.x = win.LONG(w.ime_rect.x)
	cand.ptCurrentPos.y = win.LONG(w.ime_rect.y + w.ime_rect.h)
	cand.rcArea = comp.rcArea
	_ = ImmSetCandidateWindow(himc, &cand)
	return true
}

@(private, require_results)
ime_read_string :: proc "contextless" (w: ^Windows_Window, index: win.DWORD, dst: []u16) -> int {
	himc := ImmGetContext(w.hwnd)
	if himc == nil || len(dst) == 0 {
		return 0
	}
	defer _ = ImmReleaseContext(w.hwnd, himc)
	need := ImmGetCompositionStringW(himc, index, nil, 0)
	if need == 0 {
		return 0
	}
	cap_bytes := win.DWORD(len(dst) * 2)
	want := need
	if want > cap_bytes {
		want = cap_bytes
	}
	// Whole code units only: an odd byte cap from a foreign
	// buffer shape would split a surrogate pair.
	want &~= win.DWORD(1)
	if want == 0 {
		return 0
	}
	got := ImmGetCompositionStringW(himc, index, win.LPVOID(raw_data(dst)), want)
	if got == 0 {
		return 0
	}
	n := int(got) / 2
	if n > len(dst) {
		n = len(dst)
	}
	if n < 0 {
		n = 0
	}
	return n
}

@(private, require_results)
ime_read_cursorpos :: proc "contextless" (w: ^Windows_Window) -> int {
	himc := ImmGetContext(w.hwnd)
	if himc == nil {
		return 0
	}
	defer _ = ImmReleaseContext(w.hwnd, himc)
	need := ImmGetCompositionStringW(himc, GCS_CURSORPOS, nil, 0)
	if need < 4 {
		return 0
	}
	value: u32
	got := ImmGetCompositionStringW(himc, GCS_CURSORPOS, win.LPVOID(&value), 4)
	if got < 4 {
		return 0
	}
	if value > u32(max(i32)) {
		return int(max(i32))
	}
	return int(value)
}

// ime_push_preedit decodes unit_count UTF-16 units from buf
// into the scratch arena and queues Ime_Preedit with the
// UTF-16->byte cursor mapping (composition_cursor_byte_offsets).
@(private)
ime_push_preedit :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window, buf: []u16, unit_cursor: int) {
	src := buf
	if len(src) == 0 {
		return
	}
	tmp: [WIN_SCRATCH_CAP]byte
	n := utf16_to_utf8(tmp[:], src)
	text := scratch_copy(b, string(tmp[:n]))
	if len(text) == 0 {
		return
	}
	cb, ce := composition_cursor_byte_offsets(src, unit_cursor)
	// The scratch copy can truncate at the arena cap; clamp
	// the cursor into the delivered text so offsets never
	// point past its end.
	if cb > i32(len(text)) {
		cb = i32(len(text))
	}
	if ce > i32(len(text)) {
		ce = i32(len(text))
	}
	if ce < cb {
		ce = cb
	}
	_ = queue_push(b, Event(Ime_Preedit{
		window = w.handle,
		text = text,
		cursor_begin = cb,
		cursor_end = ce,
	}))
}

// ime_push_commit decodes finished composition text and
// queues Ime_Commit.
@(private)
ime_push_commit :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window, buf: []u16) {
	if len(buf) == 0 {
		return
	}
	tmp: [WIN_SCRATCH_CAP]byte
	n := utf16_to_utf8(tmp[:], buf)
	text := scratch_copy(b, string(tmp[:n]))
	if len(text) == 0 {
		return
	}
	_ = queue_push(b, Event(Ime_Commit{window = w.handle, text = text}))
}

// ime_clear_preedit queues the empty Ime_Preedit (-1/-1) that
// hides the old preedit, as on Linux.
@(private)
ime_clear_preedit :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window) {
	_ = queue_push(b, Event(Ime_Preedit{window = w.handle, text = "", cursor_begin = -1, cursor_end = -1}))
}

// ime_deliver applies one composition step: the Ime_Plan
// (ime_convert.odin) decides clear/commit/preedit order.
@(private)
ime_deliver :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window, plan: Ime_Plan, preedit_units: []u16, unit_cursor: int, commit_units: []u16) {
	if plan.clear_preedit {
		ime_clear_preedit(b, w)
		w.ime_preedit_applied = false
	}
	if plan.has_commit {
		ime_push_commit(b, w, commit_units)
	}
	if plan.has_preedit {
		ime_push_preedit(b, w, preedit_units, unit_cursor)
		w.ime_preedit_applied = len(preedit_units) > 0
	}
}

// handle_ime_start begins a composition: mark active (so
// WM_CHAR is suppressed), anchor the candidate window at the
// caret rect, and reset the preedit tracking.
@(private)
handle_ime_start :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window) {
	_ = b
	w.ime_active = true
	w.ime_preedit_applied = false
	_ = ime_ensure_positioned(w)
}

// handle_ime_composition handles one WM_IME_COMPOSITION
// update (lParam carries the GCS_* flags). GCS_RESULTSTR is
// finished text; GCS_COMPSTR is the new preedit. A result
// with no COMPSTR (some IMEs send result alone) still clears
// the old preedit and commits, mirroring Linux done order.
@(private)
handle_ime_composition :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window, w_param: win.WPARAM, l_param: win.LPARAM) {
	_ = w_param
	_ = ime_ensure_positioned(w)
	flags := win.DWORD(l_param)
	has_result := flags & GCS_RESULTSTR != 0
	has_comp := flags & GCS_COMPSTR != 0
	commit_n := 0
	if has_result {
		commit_n = ime_read_string(w, GCS_RESULTSTR, w.ime_result_buf[:])
	}
	preedit_n := 0
	cursor := 0
	if has_comp {
		preedit_n = ime_read_string(w, GCS_COMPSTR, w.ime_comp_buf[:])
		cursor = ime_read_cursorpos(w)
	}
	plan := ime_plan_for(w.ime_preedit_applied, commit_n > 0, preedit_n > 0, false)
	w.ime_active = true
	ime_deliver(b, w, plan, w.ime_comp_buf[:preedit_n], cursor, w.ime_result_buf[:commit_n])
}

// handle_ime_end finishes a composition (WM_IME_ENDCOMPOSITION
// arrives after the final WM_IME_COMPOSITION carrying any
// GCS_RESULTSTR): the last composition read is the committed
// text only if the IME left it in GCS_RESULTSTR; deliver it,
// clear any shown preedit, and re-enable WM_CHAR delivery.
@(private)
handle_ime_end :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window) {
	n := ime_read_string(w, GCS_RESULTSTR, w.ime_comp_buf[:])
	plan := ime_plan_for(w.ime_preedit_applied, n > 0, false, true)
	ime_deliver(b, w, plan, nil, 0, w.ime_comp_buf[:n])
	w.ime_active = false
	w.ime_preedit_applied = false
}
