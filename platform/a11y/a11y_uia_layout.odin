// UI Automation COM layout types (M3 R2, portable): the
// vtable shapes, UiaRect and VARIANT struct exactly as
// UIAutomationCore.h / oaidl.h declare them, using plain
// scalar types (HRESULT=i32, ULONG=u32, INT=i32, BOOL=b32,
// BSTR=^u16, LPCWSTR=cstring16) so the layout tests pin
// them on every OS (a11y_windows_layout_test.odin has no
// build tag). The windows-only method files cast at the
// foreign boundary (win.HRESULT is distinct i32 there).
package platform

// HRESULT result codes used by the provider.
UIA_S_OK :: i32(0)
UIA_E_FAIL :: i32(-2147467259)
UIA_E_NOINTERFACE :: i32(-2147467262)
UIA_E_INVALIDARG :: i32(-2147024809)
UIA_E_NOTIMPL :: i32(-2147467263)
UIA_E_ELEMENTNOTAVAILABLE :: i32(-2144629755)

// UiaRect (uiautomationcore.h): four doubles, screen coords.
A11y_Uia_Rect :: struct {
	left, top, width, height: f64,
}

// VARIANT (oaidl.h): 16 bytes on 64-bit (vt at 0, union at 8).
A11y_Variant :: struct {
	vt:     u16,
	w_res1: u16,
	w_res2: u16,
	w_res3: u16,
	union_: [8]byte,
}

// GUID (winnt.h): same 16-byte layout on every OS.
A11y_Guid :: struct {
	data1: u32,
	data2: u16,
	data3: u16,
	data4: [8]u8,
}

guid_eq_portable :: proc "contextless" (a, b: A11y_Guid) -> bool {
	return a.data1 == b.data1 && a.data2 == b.data2 && a.data3 == b.data3 && a.data4 == b.data4
}

// UIA IIDs (uiautomationcore.h DEFINE_GUID, verified R2).
a11y_port_iid_iunknown :: A11y_Guid{data1 = 0x00000000, data2 = 0xC000, data3 = 0x0000, data4 = {0x46, 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}}
a11y_port_iid_simple :: A11y_Guid{data1 = 0xd6dd68d1, data2 = 0x86fd, data3 = 0x4332, data4 = {0x86, 0x66, 0x9a, 0xbe, 0xde, 0xa2, 0xd2, 0x4c}}
a11y_port_iid_fragment :: A11y_Guid{data1 = 0xf7063da8, data2 = 0x8359, data3 = 0x439c, data4 = {0x92, 0x97, 0xbb, 0xc5, 0x29, 0x9a, 0x7d, 0x87}}
a11y_port_iid_root :: A11y_Guid{data1 = 0x620ce2a5, data2 = 0xab8f, data3 = 0x40a9, data4 = {0x86, 0xcb, 0xde, 0x3c, 0x75, 0x59, 0x9b, 0x58}}
a11y_port_iid_invoke :: A11y_Guid{data1 = 0x54fcb24b, data2 = 0xe18e, data3 = 0x47a2, data4 = {0xb4, 0xd3, 0xec, 0xcb, 0xe7, 0x75, 0x99, 0xa2}}
a11y_port_iid_toggle :: A11y_Guid{data1 = 0x56d00bd0, data2 = 0xc4f4, data3 = 0x433c, data4 = {0xa8, 0x36, 0x1a, 0x52, 0xa5, 0x7e, 0x08, 0x92}}
a11y_port_iid_value :: A11y_Guid{data1 = 0xc7935180, data2 = 0x6fb3, data3 = 0x4201, data4 = {0xb1, 0x74, 0x7d, 0xf7, 0x3a, 0xdb, 0xf6, 0x4a}}
a11y_port_iid_range :: A11y_Guid{data1 = 0x36dc7aef, data2 = 0x33e6, data3 = 0x4691, data4 = {0xaf, 0xe1, 0x2b, 0xe7, 0x27, 0x4b, 0x3d, 0x33}}
a11y_port_iid_selection :: A11y_Guid{data1 = 0xfb8b03af, data2 = 0x3bdf, data3 = 0x48d4, data4 = {0xbd, 0x36, 0x1a, 0x65, 0x79, 0x3b, 0xe1, 0x68}}
a11y_port_iid_sel_item :: A11y_Guid{data1 = 0x2acad808, data2 = 0xb2d4, data3 = 0x452d, data4 = {0xa4, 0x07, 0x91, 0xff, 0x1a, 0xd1, 0x67, 0xb2}}
a11y_port_iid_expand :: A11y_Guid{data1 = 0xd847d3a5, data2 = 0xcab0, data3 = 0x4a98, data4 = {0x8c, 0x32, 0xec, 0xb4, 0x5c, 0x59, 0xad, 0x24}}
a11y_port_iid_scroll_item :: A11y_Guid{data1 = 0x2360c714, data2 = 0x4bf1, data3 = 0x4b26, data4 = {0xba, 0x65, 0x9b, 0x21, 0x31, 0x61, 0x27, 0xeb}}
a11y_port_iid_scroll :: A11y_Guid{data1 = 0xb38b8077, data2 = 0x1fc3, data3 = 0x42a5, data4 = {0x8c, 0xae, 0xd4, 0x0c, 0x22, 0x15, 0x05, 0x5a}}
a11y_port_iid_table :: A11y_Guid{data1 = 0x9c860395, data2 = 0x97b3, data3 = 0x490a, data4 = {0xb5, 0x2a, 0x85, 0x8c, 0xc2, 0x2a, 0xf1, 0x66}}
a11y_port_iid_table_item :: A11y_Guid{data1 = 0xb9734fa6, data2 = 0x771f, data3 = 0x4d78, data4 = {0x9c, 0x90, 0x25, 0x17, 0x99, 0x93, 0x49, 0xcd}}
a11y_port_iid_grid :: A11y_Guid{data1 = 0xb17d6187, data2 = 0x0907, data3 = 0x464b, data4 = {0xa1, 0x68, 0x0e, 0xf1, 0x7a, 0x15, 0x72, 0xb1}}
a11y_port_iid_grid_item :: A11y_Guid{data1 = 0xd02541f1, data2 = 0xfb81, data3 = 0x4d64, data4 = {0xae, 0x32, 0xf5, 0x20, 0xf8, 0xa6, 0xdb, 0xd1}}

// ---- Vtable shapes (header slots, portable signatures) -----
// HRESULT=i32, ULONG=u32, INT=i32, BOOL=b32, BSTR=^u16,
// LPCWSTR=cstring16, SAFEARRAY**=^rawptr.

A11y_Uia_Simple_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	get_provider_options: proc "system" (self: rawptr, val: ^i32) -> i32,
	get_pattern_provider: proc "system" (self: rawptr, pattern_id: i32, p_ret: ^rawptr) -> i32,
	get_property_value: proc "system" (self: rawptr, property_id: i32, p_ret: ^A11y_Variant) -> i32,
	get_host_raw: proc "system" (self: rawptr, val: ^rawptr) -> i32,
}

A11y_Uia_Fragment_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	navigate: proc "system" (self: rawptr, direction: i32, p_ret: ^rawptr) -> i32,
	get_runtime_id: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32,
	get_bounding_rectangle: proc "system" (self: rawptr, p_ret: ^A11y_Uia_Rect) -> i32,
	get_embedded_fragment_roots: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32,
	set_focus: proc "system" (self: rawptr) -> i32,
	get_fragment_root: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32,
}

A11y_Uia_Root_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	element_provider_from_point: proc "system" (self: rawptr, x: f64, y: f64, p_ret: ^rawptr) -> i32,
	get_focus: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32,
}

A11y_Uia_Invoke_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	invoke: proc "system" (self: rawptr) -> i32,
}

A11y_Uia_Toggle_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	toggle: proc "system" (self: rawptr) -> i32,
	get_toggle_state: proc "system" (self: rawptr, p_ret: ^i32) -> i32,
}

A11y_Uia_Value_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	set_value: proc "system" (self: rawptr, val: cstring16) -> i32,
	get_value: proc "system" (self: rawptr, p_ret: ^^u16) -> i32,
	get_is_read_only: proc "system" (self: rawptr, p_ret: ^b32) -> i32,
}

A11y_Uia_Range_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	set_value: proc "system" (self: rawptr, val: f64) -> i32,
	get_value: proc "system" (self: rawptr, p_ret: ^f64) -> i32,
	get_is_read_only: proc "system" (self: rawptr, p_ret: ^b32) -> i32,
	get_maximum: proc "system" (self: rawptr, p_ret: ^f64) -> i32,
	get_minimum: proc "system" (self: rawptr, p_ret: ^f64) -> i32,
	get_large_change: proc "system" (self: rawptr, p_ret: ^f64) -> i32,
	get_small_change: proc "system" (self: rawptr, p_ret: ^f64) -> i32,
}

A11y_Uia_Selection_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	get_selection: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32,
	get_can_select_multiple: proc "system" (self: rawptr, p_ret: ^b32) -> i32,
	get_is_selection_required: proc "system" (self: rawptr, p_ret: ^b32) -> i32,
}

A11y_Uia_Selection_Item_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	select: proc "system" (self: rawptr) -> i32,
	add_to_selection: proc "system" (self: rawptr) -> i32,
	remove_from_selection: proc "system" (self: rawptr) -> i32,
	get_is_selected: proc "system" (self: rawptr, p_ret: ^b32) -> i32,
	get_selection_container: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32,
}

A11y_Uia_Expand_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	expand: proc "system" (self: rawptr) -> i32,
	collapse: proc "system" (self: rawptr) -> i32,
	get_expand_collapse_state: proc "system" (self: rawptr, p_ret: ^i32) -> i32,
}

A11y_Uia_Scroll_Item_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	scroll_into_view: proc "system" (self: rawptr) -> i32,
}

A11y_Uia_Scroll_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	scroll: proc "system" (self: rawptr, horiz: i32, vert: i32) -> i32,
	set_scroll_percent: proc "system" (self: rawptr, horiz: f64, vert: f64) -> i32,
	get_horizontal_scroll_percent: proc "system" (self: rawptr, p_ret: ^f64) -> i32,
	get_vertical_scroll_percent: proc "system" (self: rawptr, p_ret: ^f64) -> i32,
	get_horizontal_view_size: proc "system" (self: rawptr, p_ret: ^f64) -> i32,
	get_vertical_view_size: proc "system" (self: rawptr, p_ret: ^f64) -> i32,
	get_horizontally_scrollable: proc "system" (self: rawptr, p_ret: ^b32) -> i32,
	get_vertically_scrollable: proc "system" (self: rawptr, p_ret: ^b32) -> i32,
}

A11y_Uia_Table_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	get_row_headers: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32,
	get_column_headers: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32,
	get_row_or_column_major: proc "system" (self: rawptr, p_ret: ^i32) -> i32,
}

A11y_Uia_Table_Item_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	get_row_header_items: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32,
	get_column_header_items: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32,
}

A11y_Uia_Grid_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	get_item: proc "system" (self: rawptr, row: i32, col: i32, p_ret: ^rawptr) -> i32,
	get_row_count: proc "system" (self: rawptr, p_ret: ^i32) -> i32,
	get_column_count: proc "system" (self: rawptr, p_ret: ^i32) -> i32,
}

A11y_Uia_Grid_Item_Vtable :: struct {
	query_interface: proc "system" (self: rawptr, riid: ^A11y_Guid, ppv: ^rawptr) -> i32,
	add_ref: proc "system" (self: rawptr) -> u32,
	release: proc "system" (self: rawptr) -> u32,
	get_row: proc "system" (self: rawptr, p_ret: ^i32) -> i32,
	get_column: proc "system" (self: rawptr, p_ret: ^i32) -> i32,
	get_row_span: proc "system" (self: rawptr, p_ret: ^i32) -> i32,
	get_column_span: proc "system" (self: rawptr, p_ret: ^i32) -> i32,
	get_containing_grid: proc "system" (self: rawptr, p_ret: ^rawptr) -> i32,
}

// Provider sub-object offsets (for QI this-adjustment
// tests): the same arithmetic the windows provider uses.
a11y_uia_subobject_offsets :: proc "contextless" () -> (simple, fragment, root_, invoke, grid_item: uintptr) {
	// Computed from a minimal mirror of the provider layout:
	// offsets are prefix sums of the vtable sizes above.
	simple = 0
	fragment = size_of(A11y_Uia_Simple_Vtable)
	root_ = fragment + size_of(A11y_Uia_Fragment_Vtable)
	invoke = root_ + size_of(A11y_Uia_Root_Vtable)
	grid_item = invoke + size_of(A11y_Uia_Invoke_Vtable) + size_of(A11y_Uia_Toggle_Vtable) +
		size_of(A11y_Uia_Value_Vtable) + size_of(A11y_Uia_Range_Vtable) +
		size_of(A11y_Uia_Selection_Vtable) + size_of(A11y_Uia_Selection_Item_Vtable) +
		size_of(A11y_Uia_Expand_Vtable) + size_of(A11y_Uia_Scroll_Item_Vtable) +
		size_of(A11y_Uia_Scroll_Vtable) + size_of(A11y_Uia_Table_Vtable) +
		size_of(A11y_Uia_Table_Item_Vtable) + size_of(A11y_Uia_Grid_Vtable)
	return
}
