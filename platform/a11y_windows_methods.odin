#+build windows
// UI Automation method bodies (M3 R2): Simple (options,
// pattern provider, property value, host raw), Fragment
// (navigate, runtime id, bounding rectangle, embedded
// roots, set focus, fragment root) and Root (element from
// point, get focus). Pattern methods are in
// a11y_windows_patterns.odin. All proc "system" with
// context restored first.
package platform

import "base:runtime"
import win "core:sys/windows"
import ui "onaz:ui"

// ---- Simple --------------------------------------------------

a11y_uia_get_provider_options :: proc "system" (self: rawptr, val: ^i32) -> i32 {
	context = runtime.default_context()
	if val != nil {
		val^ = UIA_PROVIDER_OPTIONS_SERVER_SIDE
	}
	return UIA_S_OK
}

a11y_uia_get_pattern_provider :: proc "system" (self: rawptr, pattern_id: i32, p_ret: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, 0)
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	p_ret^ = nil
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	if !a11y_uia_has_pattern(e, u32(pattern_id)) {
		return UIA_S_OK // *p_ret stays NULL: pattern unsupported
	}
	sub := a11y_uia_pattern_subobject(p, u32(pattern_id))
	if sub == nil {
		return UIA_S_OK
	}
	p_ret^ = sub
	_ = a11y_uia_addref_shared(p)
	return UIA_S_OK
}

a11y_uia_get_property_value :: proc "system" (self: rawptr, property_id: i32, p_ret: ^A11y_Variant) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, 0)
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	// Container/element-pointer properties need provider
	// cache access (plain Odin here).
	switch u32(property_id) {
	case UIA_PROP_SELECTION_ITEM_SELECTION_CONTAINER:
		parent := a11y_uia_cache_get(a11y_uia_cache_for(p.bridge), p.bridge, e.parent, p.hwnd)
		if parent != nil {
			items := []rawptr{rawptr(&parent.if_simple)}
			a11y_uia_variant_unknown_array(p_ret, items)
		} else {
			a11y_uia_variant_init(p_ret)
		}
		return UIA_S_OK
	case UIA_PROP_GRID_ITEM_CONTAINING_GRID:
		parent := a11y_uia_cache_get(a11y_uia_cache_for(p.bridge), p.bridge, e.parent, p.hwnd)
		if parent != nil {
			items := []rawptr{rawptr(&parent.if_simple)}
			a11y_uia_variant_unknown_array(p_ret, items)
		} else {
			a11y_uia_variant_init(p_ret)
		}
		return UIA_S_OK
	case:
	}
	a11y_uia_property_value(p.bridge, e, u32(property_id), p_ret)
	return UIA_S_OK
}

a11y_uia_get_host_raw :: proc "system" (self: rawptr, val: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, 0)
	if p == nil || val == nil {
		return UIA_E_INVALIDARG
	}
	// The host (window) provider supplies HWND-level
	// properties (ProcessId, NativeWindowHandle, ...).
	return UiaHostProviderFromHwnd(p.hwnd, val)
}

// ---- Fragment ------------------------------------------------

a11y_uia_navigate :: proc "system" (self: rawptr, direction: i32, p_ret: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_fragment))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	p_ret^ = nil
	snap := a11y_bridge_snapshot(p.bridge)
	if snap == nil {
		return UIA_S_OK
	}
	idx := a11y_snap_index(snap, p.id)
	if idx < 0 {
		return UIA_S_OK
	}
	e := snap[idx]
	target: ui.A11y_Id
	found := false
	switch direction {
	case NAV_PARENT:
		target = e.parent
		found = target != 0
	case NAV_NEXT_SIBLING:
		target, found = a11y_sibling(snap, p.id, 1, false)
	case NAV_PREV_SIBLING:
		target, found = a11y_sibling(snap, p.id, -1, false)
	case NAV_FIRST_CHILD:
		target, found = a11y_child_at(snap, p.id, 0)
	case NAV_LAST_CHILD:
		if e.child_count > 0 {
			target, found = a11y_child_at(snap, p.id, int(e.child_count) - 1)
		}
	case:
	}
	if !found || target == 0 {
		return UIA_S_OK
	}
	prov := a11y_uia_cache_get(a11y_uia_cache_for(p.bridge), p.bridge, target, p.hwnd)
	if prov == nil {
		return UIA_S_OK
	}
	p_ret^ = rawptr(&prov.if_fragment)
	_ = a11y_uia_addref_shared(prov)
	return UIA_S_OK
}

a11y_uia_get_runtime_id :: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_fragment))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		return UIA_E_ELEMENTNOTAVAILABLE
	}
	items := a11y_uia_runtime_id_items(p.bridge, e)
	sa := a11y_uia_make_i4_array(items[:])
	p_ret^ = rawptr(sa)
	return UIA_S_OK
}

a11y_uia_get_bounding_rectangle :: proc "system" (self: rawptr, p_ret: ^A11y_Uia_Rect) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_fragment))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	e, ok := a11y_uia_node(p)
	if !ok {
		p_ret^ = {}
		return UIA_S_OK
	}
	x, y, wpt, hpt := a11y_node_abs_bounds(p.bridge, e)
	p_ret.left = f64(x)
	p_ret.top = f64(y)
	p_ret.width = f64(wpt)
	p_ret.height = f64(hpt)
	return UIA_S_OK
}

a11y_uia_get_embedded_roots :: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_fragment))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	// No embedded fragments (overlay/dialog panels are
	// separate snapshot trees merged by the bridge, not
	// embedded roots): empty VT_UNKNOWN array.
	sa := a11y_uia_safearray_unknowns(nil)
	p_ret^ = rawptr(sa)
	return UIA_S_OK
}

a11y_uia_set_focus :: proc "system" (self: rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_fragment))
	if p == nil {
		return UIA_E_INVALIDARG
	}
	ok, _ := a11y_bridge_invoke(p.bridge, p.id, .Focus)
	return ok ? UIA_S_OK : UIA_E_FAIL
}

a11y_uia_get_fragment_root :: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_fragment))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	root := a11y_uia_window_root(p.bridge, p.hwnd)
	if root == nil {
		p_ret^ = nil
		return UIA_S_OK
	}
	p_ret^ = rawptr(&root.if_root)
	_ = a11y_uia_addref_shared(root)
	return UIA_S_OK
}

// ---- Root ----------------------------------------------------

a11y_uia_element_from_point :: proc "system" (self: rawptr, x: f64, y: f64, p_ret: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_root))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	return a11y_uia_element_at_point(p, x, y, p_ret)
}

a11y_uia_root_get_focus :: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32 {
	context = runtime.default_context()
	p := a11y_uia_self(self, offset_of(A11y_Uia_Provider, if_root))
	if p == nil || p_ret == nil {
		return UIA_E_INVALIDARG
	}
	p_ret^ = nil
	snap := a11y_bridge_snapshot(p.bridge)
	if snap == nil {
		return UIA_S_OK
	}
	for e in snap {
		if .Focused in e.states {
			prov := a11y_uia_cache_get(a11y_uia_cache_for(p.bridge), p.bridge, e.id, p.hwnd)
			if prov != nil {
				p_ret^ = rawptr(&prov.if_fragment)
				_ = a11y_uia_addref_shared(prov)
			}
			return UIA_S_OK
		}
	}
	return UIA_S_OK
}

// a11y_uia_window_root returns the provider for the window
// root entry (first preorder entry).
@(private, require_results)
a11y_uia_window_root :: proc "contextless" (b: ^A11y_Bridge, hwnd: win.HWND) -> ^A11y_Uia_Provider {
	snap := a11y_bridge_snapshot(b)
	if snap == nil || len(snap) == 0 {
		return nil
	}
	return a11y_uia_cache_get(a11y_uia_cache_for(b), b, snap[0].id, hwnd)
}

// a11y_uia_element_at_point hit-tests absolute point (x,y)
// against snapshot bounds (deepest/last preorder wins).
@(private, require_results)
a11y_uia_element_at_point :: proc "contextless" (p: ^A11y_Uia_Provider, x, y: f64, out: ^rawptr) -> i32 {
	out^ = nil
	snap := a11y_bridge_snapshot(p.bridge)
	if snap == nil {
		return UIA_S_OK
	}
	best: ui.A11y_Id = 0
	for e in snap {
		if .Hidden in e.states {
			continue
		}
		bx, by, bw, bh := a11y_node_abs_bounds(p.bridge, e)
		if f64(bx) <= x && x < f64(bx + bw) && f64(by) <= y && y < f64(by + bh) {
			best = e.id
		}
	}
	if best == 0 {
		return UIA_S_OK
	}
	prov := a11y_uia_cache_get(a11y_uia_cache_for(p.bridge), p.bridge, best, p.hwnd)
	if prov != nil {
		out^ = rawptr(&prov.if_fragment)
		_ = a11y_uia_addref_shared(prov)
	}
	return UIA_S_OK
}

// a11y_uia_cache_for returns the bridge's provider cache
// (bridge-keyed fixed table, like the other backends).
@(private, require_results)
a11y_uia_cache_for :: proc "contextless" (b: ^A11y_Bridge) -> ^A11y_Uia_Cache {
	if b == nil {
		return nil
	}
	for i in 0..<len(a11y_uia_caches) {
		if a11y_uia_caches[i].bridge == b && a11y_uia_caches[i].used {
			return &a11y_uia_caches[i].cache
		}
	}
	for i in 0..<len(a11y_uia_caches) {
		if !a11y_uia_caches[i].used {
			a11y_uia_caches[i] = {bridge = b, used = true}
			return &a11y_uia_caches[i].cache
		}
	}
	return nil
}

A11y_Uia_Cache_Slot :: struct {
	bridge: ^A11y_Bridge,
	used:   bool,
	cache:  A11y_Uia_Cache,
}

a11y_uia_caches: [8]A11y_Uia_Cache_Slot
