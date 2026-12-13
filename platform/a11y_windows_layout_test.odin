package platform

import "core:testing"

// Layout pin tests (M3 R2): assert every UIA vtable struct's
// slot count and each named slot's byte offset equals
// index * size_of(rawptr) in UIAutomationCore.h order.
// The vtable types live in a11y_uia_layout.odin (portable),
// so these run on every OS including Linux CI.

@(test)
test_uia_simple_vtable_layout :: proc(t: ^testing.T) {
	ps := uintptr(size_of(rawptr))
	testing.expect_value(t, size_of(A11y_Uia_Simple_Vtable), 7 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Simple_Vtable, query_interface), 0 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Simple_Vtable, add_ref), 1 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Simple_Vtable, release), 2 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Simple_Vtable, get_provider_options), 3 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Simple_Vtable, get_pattern_provider), 4 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Simple_Vtable, get_property_value), 5 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Simple_Vtable, get_host_raw), 6 * ps)
}

@(test)
test_uia_fragment_vtable_layout :: proc(t: ^testing.T) {
	ps := uintptr(size_of(rawptr))
	testing.expect_value(t, size_of(A11y_Uia_Fragment_Vtable), 9 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Fragment_Vtable, navigate), 3 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Fragment_Vtable, get_runtime_id), 4 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Fragment_Vtable, get_bounding_rectangle), 5 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Fragment_Vtable, get_embedded_fragment_roots), 6 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Fragment_Vtable, set_focus), 7 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Fragment_Vtable, get_fragment_root), 8 * ps)
}

@(test)
test_uia_root_vtable_layout :: proc(t: ^testing.T) {
	ps := uintptr(size_of(rawptr))
	testing.expect_value(t, size_of(A11y_Uia_Root_Vtable), 5 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Root_Vtable, query_interface), 0 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Root_Vtable, element_provider_from_point), 3 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Root_Vtable, get_focus), 4 * ps)
}

@(test)
test_uia_pattern_vtable_layouts :: proc(t: ^testing.T) {
	ps := uintptr(size_of(rawptr))
	// Invoke: 4 slots.
	testing.expect_value(t, size_of(A11y_Uia_Invoke_Vtable), 4 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Invoke_Vtable, invoke), 3 * ps)
	// Toggle: 5.
	testing.expect_value(t, size_of(A11y_Uia_Toggle_Vtable), 5 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Toggle_Vtable, toggle), 3 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Toggle_Vtable, get_toggle_state), 4 * ps)
	// Value: 6.
	testing.expect_value(t, size_of(A11y_Uia_Value_Vtable), 6 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Value_Vtable, set_value), 3 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Value_Vtable, get_value), 4 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Value_Vtable, get_is_read_only), 5 * ps)
	// RangeValue: 10.
	testing.expect_value(t, size_of(A11y_Uia_Range_Vtable), 10 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Range_Vtable, set_value), 3 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Range_Vtable, get_value), 4 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Range_Vtable, get_is_read_only), 5 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Range_Vtable, get_maximum), 6 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Range_Vtable, get_minimum), 7 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Range_Vtable, get_large_change), 8 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Range_Vtable, get_small_change), 9 * ps)
	// Selection: 6.
	testing.expect_value(t, size_of(A11y_Uia_Selection_Vtable), 6 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Selection_Vtable, get_selection), 3 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Selection_Vtable, get_can_select_multiple), 4 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Selection_Vtable, get_is_selection_required), 5 * ps)
	// SelectionItem: 8.
	testing.expect_value(t, size_of(A11y_Uia_Selection_Item_Vtable), 8 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Selection_Item_Vtable, select), 3 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Selection_Item_Vtable, add_to_selection), 4 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Selection_Item_Vtable, remove_from_selection), 5 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Selection_Item_Vtable, get_is_selected), 6 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Selection_Item_Vtable, get_selection_container), 7 * ps)
	// ExpandCollapse: 6.
	testing.expect_value(t, size_of(A11y_Uia_Expand_Vtable), 6 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Expand_Vtable, expand), 3 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Expand_Vtable, collapse), 4 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Expand_Vtable, get_expand_collapse_state), 5 * ps)
	// ScrollItem: 4.
	testing.expect_value(t, size_of(A11y_Uia_Scroll_Item_Vtable), 4 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Scroll_Item_Vtable, scroll_into_view), 3 * ps)
	// Scroll: 11.
	testing.expect_value(t, size_of(A11y_Uia_Scroll_Vtable), 11 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Scroll_Vtable, scroll), 3 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Scroll_Vtable, set_scroll_percent), 4 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Scroll_Vtable, get_horizontal_scroll_percent), 5 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Scroll_Vtable, get_vertical_scroll_percent), 6 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Scroll_Vtable, get_horizontal_view_size), 7 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Scroll_Vtable, get_vertical_view_size), 8 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Scroll_Vtable, get_horizontally_scrollable), 9 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Scroll_Vtable, get_vertically_scrollable), 10 * ps)
	// Table: 6.
	testing.expect_value(t, size_of(A11y_Uia_Table_Vtable), 6 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Table_Vtable, get_row_headers), 3 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Table_Vtable, get_column_headers), 4 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Table_Vtable, get_row_or_column_major), 5 * ps)
	// TableItem: 5.
	testing.expect_value(t, size_of(A11y_Uia_Table_Item_Vtable), 5 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Table_Item_Vtable, get_row_header_items), 3 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Table_Item_Vtable, get_column_header_items), 4 * ps)
	// Grid: 6.
	testing.expect_value(t, size_of(A11y_Uia_Grid_Vtable), 6 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Grid_Vtable, get_item), 3 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Grid_Vtable, get_row_count), 4 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Grid_Vtable, get_column_count), 5 * ps)
	// GridItem: 8.
	testing.expect_value(t, size_of(A11y_Uia_Grid_Item_Vtable), 8 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Grid_Item_Vtable, get_row), 3 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Grid_Item_Vtable, get_column), 4 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Grid_Item_Vtable, get_row_span), 5 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Grid_Item_Vtable, get_column_span), 6 * ps)
	testing.expect_value(t, offset_of(A11y_Uia_Grid_Item_Vtable, get_containing_grid), 7 * ps)
}

// Portable prefix-sum this-adjustment check (the provider
// struct itself is windows-only; its offsets are sums of
// these vtable sizes — see a11y_uia_subobject_offsets).
@(test)
test_uia_subobject_offset_sums :: proc(t: ^testing.T) {
	simple, fragment, root_, invoke, grid_item := a11y_uia_subobject_offsets()
	testing.expect_value(t, simple, uintptr(0))
	testing.expect_value(t, fragment, uintptr(size_of(A11y_Uia_Simple_Vtable)))
	testing.expect_value(t, root_, uintptr(size_of(A11y_Uia_Simple_Vtable) + size_of(A11y_Uia_Fragment_Vtable)))
	testing.expect_value(t, invoke, uintptr(size_of(A11y_Uia_Simple_Vtable) + size_of(A11y_Uia_Fragment_Vtable) + size_of(A11y_Uia_Root_Vtable)))
	testing.expect(t, grid_item > invoke, "grid_item offset beyond invoke")
}

@(test)
test_uia_variant_layout :: proc(t: ^testing.T) {
	testing.expect_value(t, size_of(A11y_Variant), 16)
	testing.expect_value(t, offset_of(A11y_Variant, vt), 0)
	testing.expect_value(t, offset_of(A11y_Variant, union_), 8)
	testing.expect_value(t, size_of(A11y_Uia_Rect), 32)
	testing.expect_value(t, offset_of(A11y_Uia_Rect, left), 0)
	testing.expect_value(t, offset_of(A11y_Uia_Rect, top), 8)
	testing.expect_value(t, offset_of(A11y_Uia_Rect, width), 16)
	testing.expect_value(t, offset_of(A11y_Uia_Rect, height), 24)
}
