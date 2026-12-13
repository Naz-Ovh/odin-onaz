#+build windows
// UI Automation host glue (M3 R2): WM_GETOBJECT answering
// and per-frame event raising. The COM provider lives in
// a11y_windows*.odin; this file is the window-procedure
// side. Raise* calls pass &Fragment sub-object (the
// provider pointer UIA expects) and correctly built
// VARIANTs (old/new from the snapshot via
// a11y_uia_property_value, BSTRs client-freed after the
// raise returns… the UIA runtime copies them during the
// call, so we VariantClear after).
package platform

import "base:runtime"
import win "core:sys/windows"
import ui "onaz:ui"

// a11y_bridge_attach_windows returns the Root sub-object
// pointer for WM_GETOBJECT (nil when unattached).
@(require_results)
a11y_bridge_attach_windows :: proc "system" (b: ^A11y_Bridge, hwnd: win.HWND) -> rawptr {
	context = runtime.default_context()
	if b == nil || !hwnd_is_valid(hwnd) {
		return nil
	}
	root := a11y_uia_window_root(b, hwnd)
	if root == nil {
		return nil
	}
	return rawptr(&root.if_root)
}

// a11y_handle_getobject answers WM_GETOBJECT: lazily
// enables the snapshot on first OS ask, then returns the
// root provider through UiaReturnRawElementProvider.
@(require_results)
a11y_handle_getobject :: proc "system" (b: ^A11y_Bridge, hwnd: win.HWND, w_param: win.WPARAM, l_param: win.LPARAM) -> win.LRESULT {
	context = runtime.default_context()
	if b == nil || !b.attached {
		return 0
	}
	if err := a11y_bridge_enable(b); err != .None {
		return 0
	}
	root := a11y_bridge_attach_windows(b, hwnd)
	if root == nil {
		return 0
	}
	return UiaReturnRawElementProvider(hwnd, w_param, l_param, root)
}

// a11y_bridge_flush_windows raises UIA events from the
// latest change list. Call after each committed frame.
a11y_bridge_flush_windows :: proc "system" (b: ^A11y_Bridge, hwnd: win.HWND) {
	context = runtime.default_context()
	if b == nil || !b.enabled {
		return
	}
	ch := a11y_bridge_flush(b)
	for entry in ch.entries {
		node_entry, found := a11y_bridge_find(b, entry.id)
		kind := a11y_uia_events_for(entry, node_entry)
		switch kind {
		case .Structure_Changed:
			a11y_uia_raise_structure(b, hwnd, entry)
		case .None:
		case .Name_Changed, .Text_Changed:
			a11y_uia_raise_property(b, hwnd, entry.id, UIA_PROP_NAME)
		case .Value_Changed:
			a11y_uia_raise_property(b, hwnd, entry.id, UIA_PROP_VALUE_VALUE)
		case .Range_Value_Changed:
			a11y_uia_raise_property(b, hwnd, entry.id, UIA_PROP_RANGE_VALUE_VALUE)
		case .Toggle_State_Changed:
			a11y_uia_raise_property(b, hwnd, entry.id, UIA_PROP_TOGGLE_STATE)
		case .Expand_State_Changed:
			a11y_uia_raise_property(b, hwnd, entry.id, UIA_PROP_EXPAND_COLLAPSE_STATE)
		case .Selection_Changed:
			a11y_uia_raise_property(b, hwnd, entry.id, UIA_PROP_SELECTION_ITEM_IS_SELECTED)
		case .Is_Enabled_Changed:
			a11y_uia_raise_property(b, hwnd, entry.id, UIA_PROP_IS_ENABLED)
		case .Has_Keyboard_Focus_Changed:
			a11y_uia_raise_property(b, hwnd, entry.id, UIA_PROP_HAS_KEYBOARD_FOCUS)
		}
		_ = found
	}
	if ch.focus_changed {
		if ch.prev_focus != 0 {
			a11y_uia_raise_property(b, hwnd, ch.prev_focus, UIA_PROP_HAS_KEYBOARD_FOCUS)
		}
		if ch.focus != 0 {
			a11y_uia_raise_property(b, hwnd, ch.focus, UIA_PROP_HAS_KEYBOARD_FOCUS)
		}
	}
	if a11y_bridge_moved(b) {
		root := a11y_uia_window_root(b, hwnd)
		if root != nil {
			a11y_uia_raise_property(b, hwnd, root.id, UIA_PROP_BOUNDING_RECTANGLE)
		}
	}
}

// a11y_uia_raise_structure raises a structure-changed event
// on the changed entry's parent with its runtime id.
@(private)
a11y_uia_raise_structure :: proc "system" (b: ^A11y_Bridge, hwnd: win.HWND, ch: ui.A11y_Change) {
	context = runtime.default_context()
	if ch.parent == 0 {
		root := a11y_uia_window_root(b, hwnd)
		if root == nil {
			return
		}
		items := a11y_uia_runtime_id_of(b, root.id)
		_ = UiaRaiseStructureChangedEvent(rawptr(&root.if_fragment), UIA_STRUCTURE_CHILDREN_INVALIDATED, raw_data(items[:]), i32(len(items)))
		return
	}
	parent := a11y_uia_cache_get(a11y_uia_cache_for(b), b, ch.parent, hwnd)
	if parent == nil {
		return
	}
	typ: i32 = UIA_STRUCTURE_CHILD_ADDED if ch.kind == .Added else UIA_STRUCTURE_CHILD_REMOVED
	items := a11y_uia_runtime_id_of(b, ch.id)
	_ = UiaRaiseStructureChangedEvent(rawptr(&parent.if_fragment), typ, raw_data(items[:]), i32(len(items)))
}

// a11y_uia_runtime_id_of returns the 3-int runtime id for
// an A11y_Id (stack array; Raise copies synchronously).
@(private, require_results)
a11y_uia_runtime_id_of :: proc "contextless" (b: ^A11y_Bridge, id: ui.A11y_Id) -> [3]i32 {
	_ = b
	return {i32(win.GetCurrentProcessId()), i32(u32(id & 0xffffffff)), i32(u32(id >> 32))}
}

// a11y_uia_raise_property raises one property-changed event
// with REAL VARIANTs: new value from the snapshot (BSTRs
// SysAllocString'd, arrays client-owned SAFEARRAYs — both
// freed here after the raise, since UiaRaise* copies them
// synchronously during the call). Old value is VT_EMPTY
// (UIA accepts it; clients re-read the property).
@(private)
a11y_uia_raise_property :: proc "system" (b: ^A11y_Bridge, hwnd: win.HWND, id: ui.A11y_Id, prop: u32) {
	context = runtime.default_context()
	prov := a11y_uia_cache_get(a11y_uia_cache_for(b), b, id, hwnd)
	if prov == nil {
		return
	}
	e, ok := a11y_uia_node(prov)
	if !ok {
		return
	}
	old_var: A11y_Variant
	new_var: A11y_Variant
	a11y_uia_variant_init(&old_var)
	a11y_uia_property_value(b, e, prop, &new_var)
	_ = UiaRaiseAutomationPropertyChangedEvent(rawptr(&prov.if_fragment), win.INT(prop), &old_var, &new_var)
	a11y_uia_variant_free(&new_var)
}

// a11y_handle_getobject_bridge is the wndproc entry.
@(private, require_results)
a11y_handle_getobject_bridge :: proc "contextless" (bk: ^Windows_Backend, w: ^Windows_Window, w_param: win.WPARAM, l_param: win.LPARAM) -> bool {
	br := a11y_windows_bridge_of(bk, w)
	if br == nil || !br.attached {
		return false
	}
	res := a11y_handle_getobject(br, w.hwnd, w_param, l_param)
	a11y_uia_set_last_result(res)
	return res != 0
}

// a11y_windows_bridge_of resolves the A11y_Bridge bound to
// one window slot.
@(private, require_results)
a11y_windows_bridge_of :: proc "contextless" (bk: ^Windows_Backend, w: ^Windows_Window) -> ^A11y_Bridge {
	if bk == nil || w == nil {
		return nil
	}
	return w.a11y
}

// a11y_windows_attach binds a bridge to one open window.
@(require_results)
a11y_windows_attach :: proc(p: ^Platform, h: Window_Handle, br: ^A11y_Bridge) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	bk, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	if br == nil {
		return Platform_Error.Bad_Input
	}
	bk.windows[idx].a11y = br
	return nil
}

// a11y_uia_last_result returns the LRESULT stashed by the
// last WM_GETOBJECT answer.
@(private, require_results)
a11y_uia_last_result :: proc "contextless" () -> win.LRESULT {
	return a11y_uia_last
}

a11y_uia_last: win.LRESULT

a11y_uia_set_last_result :: proc "contextless" (r: win.LRESULT) {
	a11y_uia_last = r
}
