#+build windows
// UI Automation provider object (M3 R2): ONE COM object per
// snapshot node implementing IRawElementProviderSimple,
// IRawElementProviderFragment, IRawElementProviderFragmentRoot
// (window root only) and the pattern interfaces — each with
// its OWN vtable and IID, exactly as UIAutomationCore.h
// declares them. Vtable shapes, GUIDs, UiaRect and VARIANT
// live in a11y_uia_layout.odin (portable types, pinned by
// a11y_windows_layout_test.odin on every OS); method bodies
// live in a11y_windows_provider.odin (cache + QI),
// a11y_windows_methods.odin (Simple/Fragment/Root) and
// a11y_windows_patterns.odin. This file keeps the provider
// struct, the UIA foreign API, and the shared refcount.
// HRESULTs are portable i32 everywhere in the provider;
// uia_hr converts at the foreign boundary.
//
// The object is a struct of sixteen interface sub-objects
// (each vtable-first: the sub-object IS the interface
// pointer a client holds), then shared payload
// (bridge/id/hwmd/refcount). QI returns the matching
// sub-object pointer (this-adjustment = sub-object offset),
// AddRefs the shared refcount, and answers pattern IIDs
// ONLY when the node supports the pattern
// (a11y_uia_has_pattern). GetPatternProvider returns the
// pattern sub-object (AddRef'd) or NULL.
//
// Zero cost until a screen reader asks: WM_GETOBJECT is the
// only entry (a11y_windows_host.odin), and it calls
// a11y_bridge_enable (lazy pools + one context re-init)
// before returning the root provider.
package platform

import "base:intrinsics"
import win "core:sys/windows"
import ui "onaz:ui"

// uia_hr converts a portable i32 HRESULT code to the
// foreign win.HRESULT (distinct i32) at API boundaries.
uia_hr :: proc "contextless" (h: i32) -> win.HRESULT { return win.HRESULT(h) }

// UIA structure-change types (StructureChangeType).
UIA_STRUCTURE_CHILD_ADDED :: 0
UIA_STRUCTURE_CHILD_REMOVED :: 1
UIA_STRUCTURE_CHILDREN_INVALIDATED :: 2
UIA_STRUCTURE_CHILDREN_BULK_ADDED :: 3
UIA_STRUCTURE_CHILDREN_BULK_REMOVED :: 4

// ProviderOptions (uiautomationcore.h).
UIA_PROVIDER_OPTIONS_CLIENT_SIDE :: 0x00000001
UIA_PROVIDER_OPTIONS_SERVER_SIDE :: 0x00000002

// NavigateDirection (uiautomationcore.h).
NAV_PARENT :: 0
NAV_NEXT_SIBLING :: 1
NAV_PREV_SIBLING :: 2
NAV_FIRST_CHILD :: 3
NAV_LAST_CHILD :: 4

// Portable IIDs live in a11y_uia_layout.odin (a11y_port_iid_*).
a11y_iid_iunknown :: a11y_port_iid_iunknown
a11y_iid_iraw_simple :: a11y_port_iid_simple
a11y_iid_iraw_fragment :: a11y_port_iid_fragment
a11y_iid_iraw_root :: a11y_port_iid_root
a11y_iid_iinvoke :: a11y_port_iid_invoke
a11y_iid_itoggle :: a11y_port_iid_toggle
a11y_iid_ivalue :: a11y_port_iid_value
a11y_iid_irange :: a11y_port_iid_range
a11y_iid_iselection :: a11y_port_iid_selection
a11y_iid_iselection_item :: a11y_port_iid_sel_item
a11y_iid_iexpand :: a11y_port_iid_expand
a11y_iid_iscrollitem :: a11y_port_iid_scroll_item
a11y_iid_iscroll :: a11y_port_iid_scroll
a11y_iid_itable :: a11y_port_iid_table
a11y_iid_itable_item :: a11y_port_iid_table_item
a11y_iid_igrid :: a11y_port_iid_grid
a11y_iid_igrid_item :: a11y_port_iid_grid_item

guid_eq :: guid_eq_portable

// ---- UIA API (UIAutomationCore.dll) ------------------------

foreign import a11y_uiautomationcore "system:UIAutomationCore.lib"

@(default_calling_convention = "system")
foreign a11y_uiautomationcore {
	UiaReturnRawElementProvider :: proc(hwnd: win.HWND, wParam: win.WPARAM, lParam: win.LPARAM, el: rawptr) -> win.LRESULT ---
	UiaRaiseAutomationEvent :: proc(provider: rawptr, eventId: i32) -> i32 ---
	UiaRaiseAutomationPropertyChangedEvent :: proc(provider: rawptr, propertyId: i32, oldValue: ^A11y_Variant, newValue: ^A11y_Variant) -> i32 ---
	UiaRaiseStructureChangedEvent :: proc(provider: rawptr, structureChangeType: i32, runtimeId: [^]i32, runtimeIdLen: i32) -> i32 ---
	UiaHostProviderFromHwnd :: proc(hwnd: win.HWND, ppSocket: ^rawptr) -> i32 ---
}

// One provider object: sixteen interface sub-objects (each
// vtable-first: the sub-object IS the interface pointer a
// client holds), then shared payload. QI returns
// &sub-object; methods recover the payload by subtracting
// the sub-object offset (a11y_uia_self). Pattern sub-objects
// are always present in memory but QI/GetPatternProvider
// expose them only when the node supports the pattern.
A11y_Uia_Provider :: struct {
	if_simple:      A11y_Uia_Simple_Vtable,
	if_fragment:    A11y_Uia_Fragment_Vtable,
	if_root:        A11y_Uia_Root_Vtable,
	if_invoke:      A11y_Uia_Invoke_Vtable,
	if_toggle:      A11y_Uia_Toggle_Vtable,
	if_value:       A11y_Uia_Value_Vtable,
	if_range:       A11y_Uia_Range_Vtable,
	if_selection:   A11y_Uia_Selection_Vtable,
	if_sel_item:    A11y_Uia_Selection_Item_Vtable,
	if_expand:      A11y_Uia_Expand_Vtable,
	if_scroll_item: A11y_Uia_Scroll_Item_Vtable,
	if_scroll:      A11y_Uia_Scroll_Vtable,
	if_table:       A11y_Uia_Table_Vtable,
	if_table_item:  A11y_Uia_Table_Item_Vtable,
	if_grid:        A11y_Uia_Grid_Vtable,
	if_grid_item:   A11y_Uia_Grid_Item_Vtable,
	refcount:       u32,
	bridge:         ^A11y_Bridge,
	id:             ui.A11y_Id,
	hwnd:           win.HWND,
}

// A11y_Uia_Cache is the per-window provider cache (identity
// map id -> provider). Fixed size; overflow reuses slot 0.
A11y_Uia_Cache :: struct {
	provs: [64]A11y_Uia_Provider,
	used:  [64]bool,
}

// a11y_uia_self recovers the payload from ANY sub-object
// pointer (subtract the sub-object's field offset).
@(private, require_results)
a11y_uia_self :: proc "contextless" (self: rawptr, off: uintptr) -> ^A11y_Uia_Provider {
	if self == nil {
		return nil
	}
	return cast(^A11y_Uia_Provider)cast(rawptr)(uintptr(self) - off)
}

// addref/release on the SHARED refcount (atomic: UIA clients
// may call from any apartment thread). Ordering: AcqRel —
// the increment must be visible before any subsequent
// method reads the object; the decrement's zero crossing
// publishes destruction. -vet-atomic-access clean (the
// field is only touched through these intrinsics).
a11y_uia_addref_shared :: proc "contextless" (p: ^A11y_Uia_Provider) -> u32 {
	if p == nil {
		return 0
	}
	return intrinsics.atomic_add_explicit(&p.refcount, 1, .Acq_Rel) + 1
}

a11y_uia_release_shared :: proc "contextless" (p: ^A11y_Uia_Provider) -> u32 {
	if p == nil {
		return 0
	}
	return intrinsics.atomic_sub_explicit(&p.refcount, 1, .Acq_Rel)
}
