#+build windows
// UI Automation raw-element providers (M3 R2): Simple,
// Fragment, Root method implementations + the provider
// cache + QueryInterface dispatch. Pattern methods live in
// a11y_windows_patterns.odin; VARIANT/SAFEARRAY plumbing in
// a11y_windows_variant.odin. Every method is proc "system"
// (stdcall, no Odin context): it restores
// runtime.default_context() first, then runs plain Odin.
package platform

import "base:intrinsics"
import "base:runtime"
import win "core:sys/windows"
import ui "onaz:ui"

// ---- Cache ---------------------------------------------------

// a11y_uia_cache_get returns the cached provider for id,
// creating one (refcount 1, vtables installed) when absent.
@(private, require_results)
a11y_uia_cache_get :: proc "contextless" (c: ^A11y_Uia_Cache, b: ^A11y_Bridge, id: ui.A11y_Id, hwnd: win.HWND) -> ^A11y_Uia_Provider {
	if c == nil || id == 0 {
		return nil
	}
	for i in 0..<len(c.provs) {
		if c.used[i] && c.provs[i].id == id && c.provs[i].bridge == b {
			return &c.provs[i]
		}
	}
	slot := -1
	for i in 0..<len(c.provs) {
		if !c.used[i] {
			slot = i
			break
		}
	}
	if slot < 0 {
		slot = 0 // documented degradation when full
	}
	c.used[slot] = true
	p := &c.provs[slot]
	p^ = {}
	// Initial refcount 1 (no other thread can see the slot
	// yet: cache_get runs on the owner thread serially).
	intrinsics.atomic_store_explicit(&p.refcount, u32(1), .Relaxed)
	p.bridge = b
	p.id = id
	p.hwnd = hwnd
	a11y_uia_init_vtables(p)
	return p
}

// a11y_uia_init_vtables installs all sixteen interface
// vtables (function pointers into this package's methods).
@(private)
a11y_uia_init_vtables :: proc "contextless" (p: ^A11y_Uia_Provider) {
	p.if_simple = A11y_Uia_Simple_Vtable{
		query_interface = a11y_uia_qi_simple,
		add_ref = a11y_uia_addref_simple,
		release = a11y_uia_release_simple,
		get_provider_options = a11y_uia_get_provider_options,
		get_pattern_provider = a11y_uia_get_pattern_provider,
		get_property_value = a11y_uia_get_property_value,
		get_host_raw = a11y_uia_get_host_raw,
	}
	p.if_fragment = A11y_Uia_Fragment_Vtable{
		query_interface = a11y_uia_qi_fragment,
		add_ref = a11y_uia_addref_fragment,
		release = a11y_uia_release_fragment,
		navigate = a11y_uia_navigate,
		get_runtime_id = a11y_uia_get_runtime_id,
		get_bounding_rectangle = a11y_uia_get_bounding_rectangle,
		get_embedded_fragment_roots = a11y_uia_get_embedded_roots,
		set_focus = a11y_uia_set_focus,
		get_fragment_root = a11y_uia_get_fragment_root,
	}
	p.if_root = A11y_Uia_Root_Vtable{
		query_interface = a11y_uia_qi_root,
		add_ref = a11y_uia_addref_root,
		release = a11y_uia_release_root,
		element_provider_from_point = a11y_uia_element_from_point,
		get_focus = a11y_uia_root_get_focus,
	}
	p.if_invoke = A11y_Uia_Invoke_Vtable{
		query_interface = a11y_uia_qi_invoke,
		add_ref = a11y_uia_addref_invoke,
		release = a11y_uia_release_invoke,
		invoke = a11y_uia_invoke_invoke,
	}
	p.if_toggle = A11y_Uia_Toggle_Vtable{
		query_interface = a11y_uia_qi_toggle,
		add_ref = a11y_uia_addref_toggle,
		release = a11y_uia_release_toggle,
		toggle = a11y_uia_toggle_toggle,
		get_toggle_state = a11y_uia_toggle_get_state,
	}
	p.if_value = A11y_Uia_Value_Vtable{
		query_interface = a11y_uia_qi_value,
		add_ref = a11y_uia_addref_value,
		release = a11y_uia_release_value,
		set_value = a11y_uia_value_set,
		get_value = a11y_uia_value_get,
		get_is_read_only = a11y_uia_value_is_read_only,
	}
	p.if_range = A11y_Uia_Range_Vtable{
		query_interface = a11y_uia_qi_range,
		add_ref = a11y_uia_addref_range,
		release = a11y_uia_release_range,
		set_value = a11y_uia_range_set,
		get_value = a11y_uia_range_get_value,
		get_is_read_only = a11y_uia_range_is_read_only,
		get_maximum = a11y_uia_range_get_max,
		get_minimum = a11y_uia_range_get_min,
		get_large_change = a11y_uia_range_get_large,
		get_small_change = a11y_uia_range_get_small,
	}
	p.if_selection = A11y_Uia_Selection_Vtable{
		query_interface = a11y_uia_qi_selection,
		add_ref = a11y_uia_addref_selection,
		release = a11y_uia_release_selection,
		get_selection = a11y_uia_selection_get,
		get_can_select_multiple = a11y_uia_selection_can_multi,
		get_is_selection_required = a11y_uia_selection_required,
	}
	p.if_sel_item = A11y_Uia_Selection_Item_Vtable{
		query_interface = a11y_uia_qi_sel_item,
		add_ref = a11y_uia_addref_sel_item,
		release = a11y_uia_release_sel_item,
		select = a11y_uia_sel_item_select,
		add_to_selection = a11y_uia_sel_item_add,
		remove_from_selection = a11y_uia_sel_item_remove,
		get_is_selected = a11y_uia_sel_item_is_selected,
		get_selection_container = a11y_uia_sel_item_container,
	}
	p.if_expand = A11y_Uia_Expand_Vtable{
		query_interface = a11y_uia_qi_expand,
		add_ref = a11y_uia_addref_expand,
		release = a11y_uia_release_expand,
		expand = a11y_uia_expand_expand,
		collapse = a11y_uia_expand_collapse,
		get_expand_collapse_state = a11y_uia_expand_get_state,
	}
	p.if_scroll_item = A11y_Uia_Scroll_Item_Vtable{
		query_interface = a11y_uia_qi_scroll_item,
		add_ref = a11y_uia_addref_scroll_item,
		release = a11y_uia_release_scroll_item,
		scroll_into_view = a11y_uia_scroll_item_into_view,
	}
	p.if_scroll = A11y_Uia_Scroll_Vtable{
		query_interface = a11y_uia_qi_scroll,
		add_ref = a11y_uia_addref_scroll,
		release = a11y_uia_release_scroll,
		scroll = a11y_uia_scroll_scroll,
		set_scroll_percent = a11y_uia_scroll_set_percent,
		get_horizontal_scroll_percent = a11y_uia_scroll_h_percent,
		get_vertical_scroll_percent = a11y_uia_scroll_v_percent,
		get_horizontal_view_size = a11y_uia_scroll_h_view,
		get_vertical_view_size = a11y_uia_scroll_v_view,
		get_horizontally_scrollable = a11y_uia_scroll_h_scrollable,
		get_vertically_scrollable = a11y_uia_scroll_v_scrollable,
	}
	p.if_table = A11y_Uia_Table_Vtable{
		query_interface = a11y_uia_qi_table,
		add_ref = a11y_uia_addref_table,
		release = a11y_uia_release_table,
		get_row_headers = a11y_uia_table_row_headers,
		get_column_headers = a11y_uia_table_col_headers,
		get_row_or_column_major = a11y_uia_table_major,
	}
	p.if_table_item = A11y_Uia_Table_Item_Vtable{
		query_interface = a11y_uia_qi_table_item,
		add_ref = a11y_uia_addref_table_item,
		release = a11y_uia_release_table_item,
		get_row_header_items = a11y_uia_table_item_row_items,
		get_column_header_items = a11y_uia_table_item_col_items,
	}
	p.if_grid = A11y_Uia_Grid_Vtable{
		query_interface = a11y_uia_qi_grid,
		add_ref = a11y_uia_addref_grid,
		release = a11y_uia_release_grid,
		get_item = a11y_uia_grid_get_item,
		get_row_count = a11y_uia_grid_row_count,
		get_column_count = a11y_uia_grid_col_count,
	}
	p.if_grid_item = A11y_Uia_Grid_Item_Vtable{
		query_interface = a11y_uia_qi_grid_item,
		add_ref = a11y_uia_addref_grid_item,
		release = a11y_uia_release_grid_item,
		get_row = a11y_uia_grid_item_row,
		get_column = a11y_uia_grid_item_col,
		get_row_span = a11y_uia_grid_item_row_span,
		get_column_span = a11y_uia_grid_item_col_span,
		get_containing_grid = a11y_uia_grid_item_container,
	}
}

// a11y_uia_node resolves a provider to its snapshot entry.
@(private, require_results)
a11y_uia_node :: proc "contextless" (p: ^A11y_Uia_Provider) -> (ui.A11y_Node, bool) {
	if p == nil || p.bridge == nil || p.id == 0 {
		return {}, false
	}
	return a11y_bridge_find(p.bridge, p.id)
}

// ---- QueryInterface ----------------------------------------
// Identity rule: IUnknown always answers with the Simple
// sub-object pointer (any sub-object's QI(IUnknown) returns
// the same canonical pointer, so IUnknown identity is
// stable across interfaces — COM requirement).

a11y_uia_qi_simple :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, 0), riid, ppv)
}
a11y_uia_qi_fragment :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_fragment)), riid, ppv)
}
a11y_uia_qi_root :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_root)), riid, ppv)
}
a11y_uia_qi_invoke :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_invoke)), riid, ppv)
}
a11y_uia_qi_toggle :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_toggle)), riid, ppv)
}
a11y_uia_qi_value :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_value)), riid, ppv)
}
a11y_uia_qi_range :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_range)), riid, ppv)
}
a11y_uia_qi_selection :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_selection)), riid, ppv)
}
a11y_uia_qi_sel_item :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_sel_item)), riid, ppv)
}
a11y_uia_qi_expand :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_expand)), riid, ppv)
}
a11y_uia_qi_scroll_item :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_scroll_item)), riid, ppv)
}
a11y_uia_qi_scroll :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_scroll)), riid, ppv)
}
a11y_uia_qi_table :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_table)), riid, ppv)
}
a11y_uia_qi_table_item :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_table_item)), riid, ppv)
}
a11y_uia_qi_grid :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_grid)), riid, ppv)
}
a11y_uia_qi_grid_item :: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	return a11y_uia_qi_dispatch(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_grid_item)), riid, ppv)
}

// a11y_uia_qi_dispatch answers QI for one provider payload.
// On success *ppv is the matching sub-object and the shared
// refcount is incremented (COM QI contract).
@(private, require_results)
a11y_uia_qi_dispatch :: proc(p: ^A11y_Uia_Provider, riid: ^A11y_Guid, ppv: ^rawptr) -> i32 {
	context = runtime.default_context()
	if p == nil || riid == nil || ppv == nil {
		return UIA_E_INVALIDARG
	}
	ppv^ = nil
	r := riid^
	answer :: proc(p_: ^A11y_Uia_Provider, ppv_: ^rawptr, ptr: rawptr) -> i32 {
		ppv_^ = ptr
		_ = a11y_uia_addref_shared(p_)
		return UIA_S_OK
	}
	if guid_eq(r, a11y_iid_iunknown) || guid_eq(r, a11y_iid_iraw_simple) {
		return answer(p, ppv, rawptr(&p.if_simple))
	}
	if guid_eq(r, a11y_iid_iraw_fragment) {
		return answer(p, ppv, rawptr(&p.if_fragment))
	}
	is_root := a11y_uia_is_window_root(p)
	if guid_eq(r, a11y_iid_iraw_root) && is_root {
		return answer(p, ppv, rawptr(&p.if_root))
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_NOINTERFACE
	}
	if pid, hit := a11y_uia_pattern_for_iid(r); hit && a11y_uia_has_pattern(e, pid) {
		return answer(p, ppv, a11y_uia_pattern_subobject(p, pid))
	}
	return UIA_E_NOINTERFACE
}

// a11y_uia_pattern_for_iid maps a pattern IID to its UIA
// pattern id (header order), or false.
@(private, require_results)
a11y_uia_pattern_for_iid :: proc "contextless" (g: A11y_Guid) -> (u32, bool) {
	if guid_eq(g, a11y_iid_iinvoke) { return UIA_PATTERN_INVOKE, true }
	if guid_eq(g, a11y_iid_itoggle) { return UIA_PATTERN_TOGGLE, true }
	if guid_eq(g, a11y_iid_ivalue) { return UIA_PATTERN_VALUE, true }
	if guid_eq(g, a11y_iid_irange) { return UIA_PATTERN_RANGE_VALUE, true }
	if guid_eq(g, a11y_iid_iselection) { return UIA_PATTERN_SELECTION, true }
	if guid_eq(g, a11y_iid_iselection_item) { return UIA_PATTERN_SELECTION_ITEM, true }
	if guid_eq(g, a11y_iid_iexpand) { return UIA_PATTERN_EXPAND_COLLAPSE, true }
	if guid_eq(g, a11y_iid_iscrollitem) { return UIA_PATTERN_SCROLL_ITEM, true }
	if guid_eq(g, a11y_iid_iscroll) { return UIA_PATTERN_SCROLL, true }
	if guid_eq(g, a11y_iid_itable) { return UIA_PATTERN_TABLE, true }
	if guid_eq(g, a11y_iid_itable_item) { return UIA_PATTERN_TABLE_ITEM, true }
	if guid_eq(g, a11y_iid_igrid) { return UIA_PATTERN_GRID, true }
	if guid_eq(g, a11y_iid_igrid_item) { return UIA_PATTERN_GRID_ITEM, true }
	return 0, false
}

// a11y_uia_pattern_subobject returns the sub-object pointer
// for a pattern id (the interface pointer clients hold).
@(private, require_results)
a11y_uia_pattern_subobject :: proc "contextless" (p: ^A11y_Uia_Provider, pid: u32) -> rawptr {
	switch pid {
	case UIA_PATTERN_INVOKE: return rawptr(&p.if_invoke)
	case UIA_PATTERN_TOGGLE: return rawptr(&p.if_toggle)
	case UIA_PATTERN_VALUE: return rawptr(&p.if_value)
	case UIA_PATTERN_RANGE_VALUE: return rawptr(&p.if_range)
	case UIA_PATTERN_SELECTION: return rawptr(&p.if_selection)
	case UIA_PATTERN_SELECTION_ITEM: return rawptr(&p.if_sel_item)
	case UIA_PATTERN_EXPAND_COLLAPSE: return rawptr(&p.if_expand)
	case UIA_PATTERN_SCROLL_ITEM: return rawptr(&p.if_scroll_item)
	case UIA_PATTERN_SCROLL: return rawptr(&p.if_scroll)
	case UIA_PATTERN_TABLE: return rawptr(&p.if_table)
	case UIA_PATTERN_TABLE_ITEM: return rawptr(&p.if_table_item)
	case UIA_PATTERN_GRID: return rawptr(&p.if_grid)
	case UIA_PATTERN_GRID_ITEM: return rawptr(&p.if_grid_item)
	case:
		return nil
	}
}

// a11y_uia_is_window_root reports whether id is the window
// root entry (role Window / first preorder entry).
@(private, require_results)
a11y_uia_is_window_root :: proc "contextless" (p: ^A11y_Uia_Provider) -> bool {
	if p == nil || p.bridge == nil {
		return false
	}
	snap := a11y_bridge_snapshot(p.bridge)
	return snap != nil && len(snap) > 0 && snap[0].id == p.id
}

// ---- AddRef/Release (shared refcount, per sub-object) ------

a11y_uia_addref_simple :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, 0))
}
a11y_uia_release_simple :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, 0))
}
a11y_uia_addref_fragment :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_fragment)))
}
a11y_uia_release_fragment :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_fragment)))
}
a11y_uia_addref_root :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_root)))
}
a11y_uia_release_root :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_root)))
}
a11y_uia_addref_invoke :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_invoke)))
}
a11y_uia_release_invoke :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_invoke)))
}
a11y_uia_addref_toggle :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_toggle)))
}
a11y_uia_release_toggle :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_toggle)))
}
a11y_uia_addref_value :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_value)))
}
a11y_uia_release_value :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_value)))
}
a11y_uia_addref_range :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_range)))
}
a11y_uia_release_range :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_range)))
}
a11y_uia_addref_selection :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_selection)))
}
a11y_uia_release_selection :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_selection)))
}
a11y_uia_addref_sel_item :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_sel_item)))
}
a11y_uia_release_sel_item :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_sel_item)))
}
a11y_uia_addref_expand :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_expand)))
}
a11y_uia_release_expand :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_expand)))
}
a11y_uia_addref_scroll_item :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_scroll_item)))
}
a11y_uia_release_scroll_item :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_scroll_item)))
}
a11y_uia_addref_scroll :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_scroll)))
}
a11y_uia_release_scroll :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_scroll)))
}
a11y_uia_addref_table :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_table)))
}
a11y_uia_release_table :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_table)))
}
a11y_uia_addref_table_item :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_table_item)))
}
a11y_uia_release_table_item :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_table_item)))
}
a11y_uia_addref_grid :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_grid)))
}
a11y_uia_release_grid :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_grid)))
}
a11y_uia_addref_grid_item :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_addref_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_grid_item)))
}
a11y_uia_release_grid_item :: proc "system" (self: rawptr) -> u32 {
	context = runtime.default_context()
	return a11y_uia_release_shared(a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_grid_item)))
}
