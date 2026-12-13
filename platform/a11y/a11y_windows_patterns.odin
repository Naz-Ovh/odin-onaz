#+build windows
// UI Automation pattern providers (M3 R2): each pattern is
// its own interface with its own vtable/IID (verified
// against uiautomationcore.h), implemented as methods on
// the shared provider sub-objects. Signatures follow the
// header exactly: Invoke(); Toggle()+get_ToggleState;
// SetValue(BSTR)+get_Value(BSTR*)+get_IsReadOnly(BOOL*);
// RangeValue SetValue(double)+getters (doubles/BOOL);
// Selection GetSelection(SAFEARRAY**)+CanSelectMultiple/
// IsSelectionRequired; SelectionItem Select/Add/
// Remove+IsSelected/SelectionContainer; ExpandCollapse
// Expand/Collapse+state; ScrollItem ScrollIntoView; Scroll
// Scroll/SetScrollPercent + 5 getters; Table row/col
// headers (SAFEARRAY**) + major; TableItem header items;
// Grid GetItem(row,col)+counts; GridItem row/col/spans/
// containing grid.
package platform

import "base:runtime"
import win "core:sys/windows"

// ---- Invoke --------------------------------------------------

a11y_uia_invoke_invoke :: proc "system" (self: rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_invoke))
	if p == nil {
		return UIA_E_INVALIDARG
	}
	ok, _ := a11y_bridge_invoke(p.bridge, p.id, .Press)
	if ok {
		_ = UiaRaiseAutomationEvent(rawptr(&p.if_fragment), i32(UIA_EVENT_INVOKE_INVOKED))
		return UIA_S_OK
	}
	return UIA_E_FAIL
}

// ---- Toggle --------------------------------------------------

a11y_uia_toggle_toggle :: proc "system" (self: rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_toggle))
	if p == nil {
		return UIA_E_INVALIDARG
	}
	ok, _ := a11y_bridge_invoke(p.bridge, p.id, .Toggle)
	if !ok {
		ok, _ = a11y_bridge_invoke(p.bridge, p.id, .Press)
	}
	return ok ? UIA_S_OK : UIA_E_FAIL
}

a11y_uia_toggle_get_state :: proc "system" (self: rawptr, p_ret: ^i32) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_toggle))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	p_ret^ = i32(a11y_uia_toggle_state(e))
	return UIA_S_OK
}

// ---- Value (string) ------------------------------------------

a11y_uia_value_set :: proc "system" (self: rawptr, val: cstring16) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_value))
	if p == nil {
		return UIA_E_INVALIDARG
	}
	scratch: [1024]u8
	s := ""
	if val != nil {
		s = a11y_uia_wide_to_utf8(cast(^u16)cast(rawptr)val, scratch[:])
	}
	ok, _ := a11y_bridge_invoke(p.bridge, p.id, .Set_Value, s, 0)
	return ok ? UIA_S_OK : UIA_E_FAIL
}

a11y_uia_value_get :: proc "system" (self: rawptr, p_ret: ^^u16) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_value))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	p_ret^ = a11y_uia_alloc_bstr(e.value_text)
	return UIA_S_OK
}

a11y_uia_value_is_read_only :: proc "system" (self: rawptr, p_ret: ^b32) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_value))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	p_ret^ = b32(.Read_Only in e.states || .Set_Value not_in e.actions)
	return UIA_S_OK
}

// ---- RangeValue ----------------------------------------------

a11y_uia_range_set :: proc "system" (self: rawptr, val: f64) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_range))
	if p == nil {
		return UIA_E_INVALIDARG
	}
	ok, _ := a11y_bridge_invoke(p.bridge, p.id, .Set_Value, "", f32(val))
	return ok ? UIA_S_OK : UIA_E_FAIL
}

a11y_uia_range_get_value :: proc "system" (self: rawptr, p_ret: ^f64) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_range))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	p_ret^ = f64(e.value_num)
	return UIA_S_OK
}

a11y_uia_range_is_read_only :: proc "system" (self: rawptr, p_ret: ^b32) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_range))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	p_ret^ = b32(.Set_Value not_in e.actions)
	return UIA_S_OK
}

a11y_uia_range_get_max :: proc "system" (self: rawptr, p_ret: ^f64) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_range))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	p_ret^ = f64(e.max_val)
	return UIA_S_OK
}

a11y_uia_range_get_min :: proc "system" (self: rawptr, p_ret: ^f64) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_range))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	p_ret^ = f64(e.min_val)
	return UIA_S_OK
}

a11y_uia_range_get_large :: proc "system" (self: rawptr, p_ret: ^f64) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_range))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	p_ret^ = f64(e.max_val-e.min_val) / 10
	return UIA_S_OK
}

a11y_uia_range_get_small :: proc "system" (self: rawptr, p_ret: ^f64) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_range))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	step := e.step_val
	if step == 0 {
		step = 1
	}
	p_ret^ = f64(step)
	return UIA_S_OK
}

// ---- Selection -----------------------------------------------

a11y_uia_selection_get :: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_selection))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	snap := a11y_bridge_snapshot(p.bridge)
	items: [64]rawptr
	n := 0
	for e in snap {
		if e.parent == p.id && .Selected in e.states && n < len(items) {
			child := a11y_uia_cache_get(a11y_uia_cache_for(p.bridge), p.bridge, e.id, p.hwnd)
			if child != nil {
				items[n] = rawptr(&child.if_simple)
				n += 1
			}
		}
	}
	sa := a11y_uia_safearray_unknowns(items[:n])
	p_ret^ = rawptr(sa)
	return UIA_S_OK
}

a11y_uia_selection_can_multi :: proc "system" (self: rawptr, p_ret: ^b32) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_selection))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	p_ret^ = false // single-selection model (ui selection is one index)
	return UIA_S_OK
}

a11y_uia_selection_required :: proc "system" (self: rawptr, p_ret: ^b32) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_selection))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	p_ret^ = false
	return UIA_S_OK
}

// ---- SelectionItem -------------------------------------------

a11y_uia_sel_item_select :: proc "system" (self: rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_sel_item))
	if p == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	done, _ := a11y_bridge_invoke(p.bridge, e.id, .Set_Value, e.value_text, e.value_num)
	if !done {
		done, _ = a11y_bridge_invoke(p.bridge, e.id, .Press)
	}
	return done ? UIA_S_OK : UIA_E_FAIL
}

a11y_uia_sel_item_add :: proc "system" (self: rawptr) -> i32 {
	// Single-selection model: AddToSelection == Select.
	return a11y_uia_sel_item_select(self)
}

a11y_uia_sel_item_remove :: proc "system" (self: rawptr) -> i32 {
	context = runtime.default_context()
	_ = self
	return UIA_E_NOTIMPL
}

a11y_uia_sel_item_is_selected :: proc "system" (self: rawptr, p_ret: ^b32) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_sel_item))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	p_ret^ = b32(a11y_uia_is_selected(e))
	return UIA_S_OK
}

a11y_uia_sel_item_container :: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_sel_item))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	p_ret^ = nil
	e, ok := a11y_uia_node(p)
	if !ok || e.parent == 0 {
		return UIA_S_OK
	}
	parent := a11y_uia_cache_get(a11y_uia_cache_for(p.bridge), p.bridge, e.parent, p.hwnd)
	if parent != nil {
		p_ret^ = rawptr(&parent.if_simple)
		_ = a11y_uia_addref_shared(parent)
	}
	return UIA_S_OK
}

// ---- ExpandCollapse ------------------------------------------

a11y_uia_expand_expand :: proc "system" (self: rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_expand))
	if p == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	if .Expanded in e.states {
		return UIA_S_OK // already expanded
	}
	done, _ := a11y_bridge_invoke(p.bridge, e.id, .Expand)
	if !done {
		done, _ = a11y_bridge_invoke(p.bridge, e.id, .Press)
	}
	return done ? UIA_S_OK : UIA_E_FAIL
}

a11y_uia_expand_collapse :: proc "system" (self: rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_expand))
	if p == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	if .Expanded not_in e.states {
		return UIA_S_OK // already collapsed
	}
	done, _ := a11y_bridge_invoke(p.bridge, e.id, .Expand)
	return done ? UIA_S_OK : UIA_E_FAIL
}

a11y_uia_expand_get_state :: proc "system" (self: rawptr, p_ret: ^i32) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_expand))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	p_ret^ = i32(a11y_uia_expand_state(e))
	return UIA_S_OK
}

// ---- ScrollItem ------------------------------------------------

a11y_uia_scroll_item_into_view :: proc "system" (self: rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_scroll_item))
	if p == nil {
		return UIA_E_INVALIDARG
	}
	ok, _ := a11y_bridge_invoke(p.bridge, p.id, .Scroll_Into_View)
	return ok ? UIA_S_OK : UIA_E_FAIL
}

// ---- Scroll ----------------------------------------------------

a11y_uia_scroll_scroll :: proc "system" (self: rawptr, horiz: win.INT, vert: win.INT) -> i32 {
	context = runtime.default_context()
	_ = horiz
	_ = vert
	_ = self
	// ui scroll is driven by wheel events the host owns;
	// UIA Scroll is best-effort here (no direct ui API).
	// Returning S_OK without moving is wrong for clients
	// that then read percent getters (they unchanged), so
	// report UIA_E_ELEMENTNOTAVAILABLE honestly.
	return UIA_E_ELEMENTNOTAVAILABLE
}

a11y_uia_scroll_set_percent :: proc "system" (self: rawptr, horiz: f64, vert: f64) -> i32 {
	context = runtime.default_context()
	_ = horiz
	_ = vert
	_ = self
	return UIA_E_ELEMENTNOTAVAILABLE
}

a11y_uia_scroll_h_percent :: proc "system" (self: rawptr, p_ret: ^f64) -> i32 {
	return a11y_uia_scroll_percent_impl(self, p_ret, false)
}
a11y_uia_scroll_v_percent :: proc "system" (self: rawptr, p_ret: ^f64) -> i32 {
	return a11y_uia_scroll_percent_impl(self, p_ret, true)
}

a11y_uia_scroll_percent_impl :: proc "system" (self: rawptr, p_ret: ^f64, vert: bool) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_scroll))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	_ = vert
	// No scroll-offset surface in the snapshot: report 0
	// percent (documented gap; clients re-read after real
	// wheel scrolling updates the snapshot).
	p_ret^ = 0
	return UIA_S_OK
}

a11y_uia_scroll_h_view :: proc "system" (self: rawptr, p_ret: ^f64) -> i32 {
	return a11y_uia_scroll_view_impl(self, p_ret, false)
}
a11y_uia_scroll_v_view :: proc "system" (self: rawptr, p_ret: ^f64) -> i32 {
	return a11y_uia_scroll_view_impl(self, p_ret, true)
}

a11y_uia_scroll_view_impl :: proc "system" (self: rawptr, p_ret: ^f64, vert: bool) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_scroll))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	_ = vert
	p_ret^ = 100 // whole content visible (no viewport model)
	return UIA_S_OK
}

a11y_uia_scroll_h_scrollable :: proc "system" (self: rawptr, p_ret: ^b32) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_scroll))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	p_ret^ = false
	return UIA_S_OK
}
a11y_uia_scroll_v_scrollable :: proc "system" (self: rawptr, p_ret: ^b32) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_scroll))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	p_ret^ = true
	return UIA_S_OK
}

// ---- Table -----------------------------------------------------

a11y_uia_table_row_headers :: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_table))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	return a11y_uia_table_headers_impl(p, p_ret, true)
}
a11y_uia_table_col_headers :: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_table))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	return a11y_uia_table_headers_impl(p, p_ret, false)
}

a11y_uia_table_headers_impl :: proc(p: ^A11y_Uia_Provider, p_ret: ^rawptr, rows: bool) -> i32 {
	context = runtime.default_context()
	snap := a11y_bridge_snapshot(p.bridge)
	items: [64]rawptr
	n := 0
	if snap != nil {
		for e in snap {
			if e.parent == p.id && n < len(items) {
				if rows && e.role == .Row {
					child := a11y_uia_cache_get(a11y_uia_cache_for(p.bridge), p.bridge, e.id, p.hwnd)
					if child != nil {
						items[n] = rawptr(&child.if_simple)
						n += 1
					}
				}
				if !rows && e.role == .Column_Header {
					child := a11y_uia_cache_get(a11y_uia_cache_for(p.bridge), p.bridge, e.id, p.hwnd)
					if child != nil {
						items[n] = rawptr(&child.if_simple)
						n += 1
					}
				}
			}
		}
	}
	sa := a11y_uia_safearray_unknowns(items[:n])
	p_ret^ = rawptr(sa)
	return UIA_S_OK
}

a11y_uia_table_major :: proc "system" (self: rawptr, p_ret: ^i32) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_table))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	p_ret^ = 0 // RowOrColumnMajor_RowMajor
	return UIA_S_OK
}

a11y_uia_table_item_row_items :: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_table_item))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	// Row header items for a cell = its row header cell;
	// the snapshot has no separate header-cell link, so
	// return the row's first cell when resolvable.
	sa := a11y_uia_row_header_items(p)
	p_ret^ = rawptr(sa)
	return UIA_S_OK
}
a11y_uia_table_item_col_items :: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_table_item))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	sa := a11y_uia_col_header_items(p)
	p_ret^ = rawptr(sa)
	return UIA_S_OK
}

a11y_uia_row_header_items :: proc(p: ^A11y_Uia_Provider) -> rawptr {
	context = runtime.default_context()
	e, ok := a11y_uia_node(p)
	if !ok {
		return rawptr(a11y_uia_safearray_unknowns(nil))
	}
	snap := a11y_bridge_snapshot(p.bridge)
	items: [1]rawptr
	n := 0
	if snap != nil {
		for c in snap {
			if c.parent == e.parent && c.role == .Row && n < len(items) {
				child := a11y_uia_cache_get(a11y_uia_cache_for(p.bridge), p.bridge, c.id, p.hwnd)
				if child != nil {
					items[n] = rawptr(&child.if_simple)
					n += 1
				}
			}
		}
	}
	return rawptr(a11y_uia_safearray_unknowns(items[:n]))
}

a11y_uia_col_header_items :: proc(p: ^A11y_Uia_Provider) -> rawptr {
	context = runtime.default_context()
	e, ok := a11y_uia_node(p)
	if !ok {
		return rawptr(a11y_uia_safearray_unknowns(nil))
	}
	snap := a11y_bridge_snapshot(p.bridge)
	items: [1]rawptr
	n := 0
	if snap != nil {
		for c in snap {
			if c.parent == e.parent && c.role == .Column_Header && n < len(items) {
				child := a11y_uia_cache_get(a11y_uia_cache_for(p.bridge), p.bridge, c.id, p.hwnd)
				if child != nil {
					items[n] = rawptr(&child.if_simple)
					n += 1
				}
			}
		}
	}
	return rawptr(a11y_uia_safearray_unknowns(items[:n]))
}

// ---- Grid ------------------------------------------------------

a11y_uia_grid_get_item :: proc "system" (self: rawptr, row: win.INT, col: win.INT, p_ret: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_grid))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	p_ret^ = nil
	snap := a11y_bridge_snapshot(p.bridge)
	if snap == nil {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	rows_seen := i32(-1)
	for e in snap {
		if e.parent != p.id || e.role != .Row {
			continue
		}
		rows_seen += 1
		if rows_seen != row {
			continue
		}
		cols_seen := i32(-1)
		for c in snap {
			if c.parent == e.id && c.role == .Cell {
				cols_seen += 1
				if cols_seen == col {
					child := a11y_uia_cache_get(a11y_uia_cache_for(p.bridge), p.bridge, c.id, p.hwnd)
					if child != nil {
						p_ret^ = rawptr(&child.if_simple)
						_ = a11y_uia_addref_shared(child)
					}
					return UIA_S_OK
				}
			}
		}
		return UIA_S_OK
	}
	return UIA_S_OK
}

a11y_uia_grid_row_count :: proc "system" (self: rawptr, p_ret: ^i32) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_grid))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	p_ret^ = i32(a11y_uia_grid_extent(p.bridge, e, true))
	return UIA_S_OK
}

a11y_uia_grid_col_count :: proc "system" (self: rawptr, p_ret: ^i32) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_grid))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	p_ret^ = i32(a11y_uia_grid_extent(p.bridge, e, false))
	return UIA_S_OK
}

a11y_uia_grid_item_row :: proc "system" (self: rawptr, p_ret: ^i32) -> i32 {
	return a11y_uia_grid_item_i32(self, p_ret, UIA_PROP_GRID_ITEM_ROW)
}
a11y_uia_grid_item_col :: proc "system" (self: rawptr, p_ret: ^i32) -> i32 {
	return a11y_uia_grid_item_i32(self, p_ret, UIA_PROP_GRID_ITEM_COLUMN)
}
a11y_uia_grid_item_row_span :: proc "system" (self: rawptr, p_ret: ^i32) -> i32 {
	return a11y_uia_grid_item_i32(self, p_ret, UIA_PROP_GRID_ITEM_ROW_SPAN)
}
a11y_uia_grid_item_col_span :: proc "system" (self: rawptr, p_ret: ^i32) -> i32 {
	return a11y_uia_grid_item_i32(self, p_ret, UIA_PROP_GRID_ITEM_COLUMN_SPAN)
}

a11y_uia_grid_item_i32 :: proc "system" (self: rawptr, p_ret: ^i32, prop: u32) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_grid_item))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	p_ret^ = i32(a11y_uia_grid_item_value(e, prop))
	return UIA_S_OK
}

a11y_uia_grid_item_container :: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_grid_item))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	p_ret^ = nil
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_S_OK
	}
	// Containing grid/table = nearest Table/List ancestor.
	snap := a11y_bridge_snapshot(p.bridge)
	if snap == nil {
		return UIA_S_OK
	}
	cur := e.parent
	for cur != 0 {
		anc, found := a11y_bridge_find(p.bridge, cur)
		if !found {
			break
		}
		if anc.role == .Table || anc.role == .List {
			prov := a11y_uia_cache_get(a11y_uia_cache_for(p.bridge), p.bridge, cur, p.hwnd)
			if prov != nil {
				p_ret^ = rawptr(&prov.if_simple)
				_ = a11y_uia_addref_shared(prov)
			}
			break
		}
		cur = anc.parent
	}
	return UIA_S_OK
}

// a11y_uia_wide_to_utf8 converts a NUL-terminated UTF-16
// string (Value.SetValue takes LPCWSTR, not BSTR) to UTF-8.
@(private, require_results)
a11y_uia_wide_to_utf8 :: proc(wide_in: ^u16, dst: []u8) -> string {
	context = runtime.default_context()
	if wide_in == nil {
		return ""
	}
	// Length by scan (bounded).
	ptr := cast([^]u16)cast(rawptr)wide_in
	n := 0
	for n < 4096 && ptr[n] != 0 {
		n += 1
	}
	out, _ := utf16_to_utf8_capped(dst, ptr[:n])
	return transmute(string)out
}
