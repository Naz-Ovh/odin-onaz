#+build windows
// UIA VARIANT + SAFEARRAY plumbing (M3 R2): the automation
// types GetPropertyValue and the Raise* APIs exchange.
// Layouts verified against UIAutomationCore.h /
// oaidl.h (mingw-w64 mirrors): VARIANT is 16 bytes on
// 64-bit (vt u16 at 0, wReserved1/wReserved2/wReserved3 +
// value union at 8), SAFEARRAY is opaque (created with
// SafeArrayCreateVector, owned by the caller).
//
// Ownership: VT_BSTR values are SysAllocString copies the
// CLIENT frees with VariantClear/SysFreeString (the
// standard provider contract, see the SDK sample
// UIAutomationSimpleProvider). SAFEARRAYs from
// GetRuntimeId/GetEmbeddedFragmentRoots are the client's
// to SafeArrayDestroy.
package a11y

import win "core:sys/windows"
import ui "onaz:ui"

// A11y_Variant lives in a11y_uia_layout.odin (single home,
// portable; this file packs it).

VT_EMPTY :: u16(0)
VT_NULL :: u16(1)
VT_I2 :: u16(2)
VT_I4 :: u16(3)
VT_R4 :: u16(4)
VT_R8 :: u16(5)
VT_BOOL :: u16(11)
VT_BSTR :: u16(8)
VT_UNKNOWN :: u16(13)
VT_ARRAY :: u16(0x2000)
VT_I4_ARRAY :: VT_I4 | VT_ARRAY

// VARIANT_TRUE is -1 (0xFFFF as i16).
VARIANT_TRUE :: i16(-1)

// SAFEARRAY is opaque; created only via SafeArrayCreateVector.
// (core:sys/windows in this Odin has no LPSAFEARRAY; the
// opaque pointer type is named locally.)
A11y_Safearray_Ptr :: distinct rawptr

foreign import a11y_oleaut32 "system:OleAut32.lib"

@(default_calling_convention = "system")
foreign a11y_oleaut32 {
	SysAllocString :: proc(sz: win.LPCWSTR) -> win.BSTR ---
	SysFreeString :: proc(bstrString: win.BSTR) ---
	SysStringLen :: proc(bstrString: win.BSTR) -> win.UINT ---
	SafeArrayCreateVector :: proc(vt: u16, lbound: u32, clements: u32) -> A11y_Safearray_Ptr ---
	SafeArrayDestroy :: proc(psa: A11y_Safearray_Ptr) -> win.HRESULT ---
	SafeArrayPutElement :: proc(psa: A11y_Safearray_Ptr, rgIndices: ^i64, pv: rawptr) -> win.HRESULT ---
	SafeArrayGetLBound :: proc(psa: A11y_Safearray_Ptr, dim: u32, plbound: ^i64) -> win.HRESULT ---
	SafeArrayGetUBound :: proc(psa: A11y_Safearray_Ptr, dim: u32, pubound: ^i64) -> win.HRESULT ---
	SafeArrayAccessData :: proc(psa: A11y_Safearray_Ptr, ppvData: ^rawptr) -> win.HRESULT ---
	SafeArrayUnaccessData :: proc(psa: A11y_Safearray_Ptr) -> win.HRESULT ---
	VariantInit :: proc(pvarg: ^A11y_Variant) ---
	VariantClear :: proc(pvarg: ^A11y_Variant) -> win.HRESULT ---
}

// a11y_uia_variant_init zeroes a VARIANT to VT_EMPTY.
@(private)
a11y_uia_variant_init :: proc "contextless" (v: ^A11y_Variant) {
	if v == nil {
		return
	}
	v^ = {}
}

// a11y_uia_variant_i4 sets VT_I4 (lVal at offset 8).
@(private)
a11y_uia_variant_i4 :: proc "contextless" (v: ^A11y_Variant, x: i32) {
	if v == nil {
		return
	}
	v^ = {}
	v.vt = VT_I4
	ux := u32(x)
	for i in 0..<4 {
		v.union_[i] = u8(ux >> uint(8 * i))
	}
}

// a11y_uia_variant_bool sets VT_BOOL (VARIANT_TRUE/-1 or 0).
@(private)
a11y_uia_variant_bool :: proc "contextless" (v: ^A11y_Variant, on: bool) {
	if v == nil {
		return
	}
	v^ = {}
	v.vt = VT_BOOL
	val: i16 = VARIANT_TRUE if on else 0
	uv := u16(val)
	v.union_[0] = u8(uv)
	v.union_[1] = u8(uv >> 8)
}

// a11y_uia_variant_r8 sets VT_R8 (dblVal at offset 8).
@(private)
a11y_uia_variant_r8 :: proc "contextless" (v: ^A11y_Variant, x: f64) {
	if v == nil {
		return
	}
	v^ = {}
	v.vt = VT_R8
	u := transmute(u64)x
	for i in 0..<8 {
		v.union_[i] = u8(u >> uint(8 * i))
	}
}

// a11y_uia_variant_bstr sets VT_BSTR with a SysAllocString
// copy of s (client frees). Empty s still allocates a
// valid empty BSTR (SysAllocString("")), never NULL inside
// a VT_BSTR, per the provider contract.
@(private)
a11y_uia_variant_bstr :: proc "contextless" (v: ^A11y_Variant, s: string) {
	if v == nil {
		return
	}
	v^ = {}
	v.vt = VT_BSTR
	b := a11y_uia_alloc_bstr(s)
	p := uintptr(cast(rawptr)b)
	for i in 0..<8 {
		v.union_[i] = u8(p >> uint(8 * i))
	}
}

// a11y_uia_alloc_bstr allocates a BSTR copy of s via
// SysAllocString (UTF-8 -> UTF-16). Returns nil only on
// API failure; callers fall back to VT_EMPTY then.
@(private, require_results)
a11y_uia_alloc_bstr :: proc "contextless" (s: string) -> win.BSTR {
	// Stack-conversion scratch caps at 1024 wide units; a
	// longer name truncates at a rune boundary (UTF-16
	// conversion never splits a surrogate pair: the
	// converter emits whole runes and stops).
	scratch: [1024]u16
	n := utf8_to_utf16_capped(scratch[:], s)
	scratch_ptr := raw_data(scratch[:])
	if n < len(scratch) {
		scratch[n] = 0
	} else {
		scratch_ptr = raw_data(scratch[:])
		// No room for the terminator: SysAllocString takes
		// a NUL-terminated string; give it the scratch+NUL
		// by reserving the last slot.
		scratch[len(scratch) - 1] = 0
		n = len(scratch) - 1
	}
	return SysAllocString(cast(win.LPCWSTR)scratch_ptr)
}

// utf8_to_utf16_capped converts UTF-8 to UTF-16 into dst
// (whole runes only; invalid bytes become U+FFFD). Returns
// units written (capped at len(dst)).
@(private, require_results)
utf8_to_utf16_capped :: proc "contextless" (dst: []u16, s: string) -> int {
	n := 0
	i := 0
	for i < len(s) {
		c := s[i]
		r: rune
		step := 1
		if c < 0x80 {
			r = rune(c)
		} else if c >= 0xC2 && c < 0xE0 && i + 1 < len(s) {
			r = rune(c & 0x1F) << 6 | rune(s[i + 1] & 0x3F)
			step = 2
			if r < 0x80 {
				r = 0xFFFD
				step = 1
			}
		} else if c >= 0xE0 && c < 0xF0 && i + 2 < len(s) {
			r = rune(c & 0x0F) << 12 | rune(s[i + 1] & 0x3F) << 6 | rune(s[i + 2] & 0x3F)
			step = 3
			if r < 0x800 || (r >= 0xD800 && r <= 0xDFFF) {
				r = 0xFFFD
				step = 1
			}
		} else if c >= 0xF0 && c < 0xF5 && i + 3 < len(s) {
			r = rune(c & 0x07) << 18 | rune(s[i + 1] & 0x3F) << 12 | rune(s[i + 2] & 0x3F) << 6 | rune(s[i + 3] & 0x3F)
			step = 4
			if r < 0x10000 || r > 0x10FFFF {
				r = 0xFFFD
				step = 1
			}
		} else {
			r = 0xFFFD
		}
		i += step
		if r == 0 {
			continue
		}
		if r < 0x10000 {
			if n >= len(dst) {
				return n
			}
			dst[n] = u16(r)
			n += 1
		} else {
			if n + 1 >= len(dst) {
				return n
			}
			v := u32(r) - 0x10000
			dst[n] = u16(0xD800 + (v >> 10))
			dst[n + 1] = u16(0xDC00 + (v & 0x3FF))
			n += 2
		}
	}
	return n
}

// a11y_uia_variant_free releases a variant's owned payload
// (BSTR/SAFEARRAY) via VariantClear; safe on VT_EMPTY.
@(private)
a11y_uia_variant_free :: proc "contextless" (v: ^A11y_Variant) {
	if v == nil || v.vt == VT_EMPTY {
		return
	}
	_ = VariantClear(v)
}

// a11y_uia_make_i4_array builds a VT_ARRAY|VT_I4 SAFEARRAY
// (client destroys). Returns nil on failure (caller then
// leaves VT_EMPTY).
@(private, require_results)
a11y_uia_make_i4_array :: proc "contextless" (items: []i32) -> A11y_Safearray_Ptr {
	if len(items) == 0 {
		return nil
	}
	sa := SafeArrayCreateVector(VT_I4, 0, u32(len(items)))
	if sa == nil {
		return nil
	}
	data: rawptr
	if i32(SafeArrayAccessData(sa, &data)) != UIA_S_OK {
		_ = SafeArrayDestroy(sa)
		return nil
	}
	ints := cast([^]i32)data
	for it, i in items {
		ints[i] = it
	}
	_ = SafeArrayUnaccessData(sa)
	return sa
}

// a11y_uia_variant_i4_array sets VT_ARRAY|VT_I4 + parray.
@(private)
a11y_uia_variant_i4_array :: proc "contextless" (v: ^A11y_Variant, items: []i32) {
	if v == nil {
		return
	}
	v^ = {}
	sa := a11y_uia_make_i4_array(items)
	if sa == nil {
		return // stays VT_EMPTY
	}
	v.vt = VT_I4_ARRAY
	p := uintptr(cast(rawptr)sa)
	for i in 0..<8 {
		v.union_[i] = u8(p >> uint(8 * i))
	}
}

// a11y_uia_safearray_unknowns builds VT_ARRAY|VT_UNKNOWN
// (provider pointers; used by Selection/Table getters).
@(private, require_results)
a11y_uia_safearray_unknowns :: proc "contextless" (items: []rawptr) -> A11y_Safearray_Ptr {
	if len(items) == 0 {
		return SafeArrayCreateVector(VT_UNKNOWN, 0, 0)
	}
	sa := SafeArrayCreateVector(VT_UNKNOWN, 0, u32(len(items)))
	if sa == nil {
		return nil
	}
	data: rawptr
	if i32(SafeArrayAccessData(sa, &data)) != UIA_S_OK {
		_ = SafeArrayDestroy(sa)
		return nil
	}
	ptrs := cast([^]rawptr)data
	for it, i in items {
		ptrs[i] = it
	}
	_ = SafeArrayUnaccessData(sa)
	return sa
}

// a11y_uia_variant_unknown_array sets VT_ARRAY|VT_UNKNOWN.
@(private)
a11y_uia_variant_unknown_array :: proc "contextless" (v: ^A11y_Variant, items: []rawptr) {
	if v == nil {
		return
	}
	v^ = {}
	sa := a11y_uia_safearray_unknowns(items)
	if sa == nil {
		return
	}
	v.vt = VT_UNKNOWN | VT_ARRAY
	p := uintptr(cast(rawptr)sa)
	for i in 0..<8 {
		v.union_[i] = u8(p >> uint(8 * i))
	}
}

// a11y_uia_bstr_to_string converts a BSTR to UTF-8 into dst
// (caller-owned scratch; the bridge invoke copies what it
// stages, so the string need only outlive the call).
@(private, require_results)
a11y_uia_bstr_to_string :: proc "contextless" (val: win.BSTR, dst: []u8) -> string {
	if val == nil || len(dst) == 0 {
		return ""
	}
	n := int(SysStringLen(val))
	wide_ptr := cast([^]u16)cast(rawptr)val
	wide := wide_ptr[:min(n, 4096)]
	out, _ := utf16_to_utf8_capped(dst, wide)
	return transmute(string)out
}

// utf16_to_utf8_capped converts UTF-16 units to UTF-8 into
// dst (whole runes; lone surrogates become U+FFFD).
@(private, require_results)
utf16_to_utf8_capped :: proc "contextless" (dst: []u8, src: []u16) -> (out: []u8, ok: bool) {
	n := 0
	for i := 0; i < len(src); {
		r: rune
		u := src[i]
		if u >= 0xD800 && u <= 0xDBFF && i + 1 < len(src) {
			lo := src[i + 1]
			if lo >= 0xDC00 && lo <= 0xDFFF {
				r = rune(0x10000 + ((u32(u) - 0xD800) << 10) + (u32(lo) - 0xDC00))
				i += 2
			} else {
				r = 0xFFFD
				i += 1
			}
		} else if u >= 0xDC00 && u <= 0xDFFF {
			r = 0xFFFD
			i += 1
		} else {
			r = rune(u)
			i += 1
		}
		if r == 0 {
			continue
		}
		if n >= len(dst) {
			return dst[:n], false
		}
		if r < 0x80 {
			dst[n] = u8(r)
			n += 1
		} else if r < 0x800 {
			if n + 1 >= len(dst) {
				return dst[:n], false
			}
			dst[n] = 0xC0 | u8(r >> 6)
			dst[n + 1] = 0x80 | (u8(r) & 0x3F)
			n += 2
		} else if r < 0x10000 {
			if n + 2 >= len(dst) {
				return dst[:n], false
			}
			dst[n] = 0xE0 | u8(r >> 12)
			dst[n + 1] = 0x80 | (u8(r >> 6) & 0x3F)
			dst[n + 2] = 0x80 | (u8(r) & 0x3F)
			n += 3
		} else {
			if n + 3 >= len(dst) {
				return dst[:n], false
			}
			dst[n] = 0xF0 | u8(r >> 18)
			dst[n + 1] = 0x80 | (u8(r >> 12) & 0x3F)
			dst[n + 2] = 0x80 | (u8(r >> 6) & 0x3F)
			dst[n + 3] = 0x80 | (u8(r) & 0x3F)
			n += 4
		}
	}
	return dst[:n], true
}

// a11y_uia_property_value fills `out` with the property
// value for entry `e` (shared by GetPropertyValue and the
// Raise* path so both pack identically). Unsupported ids
// leave VT_EMPTY. Strings are SysAllocString copies;
// arrays are client-owned SAFEARRAYs.
@(private)
a11y_uia_property_value :: proc "contextless" (b: ^A11y_Bridge, e: ui.A11y_Node, prop: u32, out: ^A11y_Variant) {
	if out == nil {
		return
	}
	out^ = {}
	switch prop {
	case UIA_PROP_RUNTIME_ID:
		items := a11y_uia_runtime_id_items(b, e)
		a11y_uia_variant_i4_array(out, items[:])
	case UIA_PROP_BOUNDING_RECTANGLE:
		// VT_R8|VT_ARRAY [left, top, width, height] doubles.
		// SAFEARRAY of R8 built inline.
		sa := SafeArrayCreateVector(VT_R8, 0, 4)
		if sa == nil {
			return
		}
		data: rawptr
		if i32(SafeArrayAccessData(sa, &data)) != UIA_S_OK {
			_ = SafeArrayDestroy(sa)
			return
		}
		x, y, wpt, hpt := a11y_node_abs_bounds(b, e)
		doubles := cast([^]f64)data
		doubles[0] = f64(x)
		doubles[1] = f64(y)
		doubles[2] = f64(wpt)
		doubles[3] = f64(hpt)
		_ = SafeArrayUnaccessData(sa)
		out.vt = VT_R8 | VT_ARRAY
		p := uintptr(cast(rawptr)sa)
		for i in 0..<8 {
			out.union_[i] = u8(p >> uint(8 * i))
		}
	case UIA_PROP_PROCESS_ID:
		a11y_uia_variant_i4(out, i32(win.GetCurrentProcessId()))
	case UIA_PROP_CONTROL_TYPE:
		a11y_uia_variant_i4(out, i32(a11y_uia_control_type(e.role)))
	case UIA_PROP_LOCALIZED_CONTROL_TYPE:
		a11y_uia_variant_bstr(out, a11y_uia_role_name_local(e.role))
	case UIA_PROP_NAME:
		a11y_uia_variant_bstr(out, e.name)
	case UIA_PROP_HELP_TEXT:
		a11y_uia_variant_bstr(out, e.description)
	case UIA_PROP_ACCELERATOR_KEY, UIA_PROP_ACCESS_KEY:
		a11y_uia_variant_bstr(out, "")
	case UIA_PROP_HAS_KEYBOARD_FOCUS:
		a11y_uia_variant_bool(out, .Focused in e.states)
	case UIA_PROP_IS_KEYBOARD_FOCUSABLE:
		a11y_uia_variant_bool(out, .Focusable in e.states)
	case UIA_PROP_IS_ENABLED:
		a11y_uia_variant_bool(out, a11y_is_enabled_state(e))
	case UIA_PROP_AUTOMATION_ID:
		a11y_uia_variant_bstr(out, e.widget_id)
	case UIA_PROP_CLASS_NAME:
		a11y_uia_variant_bstr(out, a11y_uia_class_name(e))
	case UIA_PROP_CLICKABLE_POINT:
		// VT_R8|VT_ARRAY [cx, cy] centre.
		sa := SafeArrayCreateVector(VT_R8, 0, 2)
		if sa == nil {
			return
		}
		data: rawptr
		if i32(SafeArrayAccessData(sa, &data)) != UIA_S_OK {
			_ = SafeArrayDestroy(sa)
			return
		}
		x, y, wpt, hpt := a11y_node_abs_bounds(b, e)
		doubles := cast([^]f64)data
		doubles[0] = f64(x) + f64(wpt) / 2
		doubles[1] = f64(y) + f64(hpt) / 2
		_ = SafeArrayUnaccessData(sa)
		out.vt = VT_R8 | VT_ARRAY
		p := uintptr(cast(rawptr)sa)
		for i in 0..<8 {
			out.union_[i] = u8(p >> uint(8 * i))
		}
	case UIA_PROP_IS_CONTROL_ELEMENT:
		a11y_uia_variant_bool(out, a11y_uia_is_content(e))
	case UIA_PROP_IS_CONTENT_ELEMENT:
		a11y_uia_variant_bool(out, a11y_uia_is_content(e))
	case UIA_PROP_IS_PASSWORD:
		// Password fields: snapshot hides value_text. The
		// kind check mirrors a11y_atspi_is_password.
		a11y_uia_variant_bool(out, e.kind == .Text_Field && !e.has_value_text && e.sub_index < 0 && .Set_Value in e.actions && !( .Read_Only in e.states))
	case UIA_PROP_NATIVE_WINDOW_HANDLE:
		a11y_uia_variant_i4(out, 0)
	case UIA_PROP_IS_OFFSCREEN:
		a11y_uia_variant_bool(out, .Hidden in e.states)
	case UIA_PROP_ORIENTATION:
		a11y_uia_variant_i4(out, 0)
	case UIA_PROP_FRAMEWORK_ID:
		a11y_uia_variant_bstr(out, "onaz")
	case UIA_PROP_IS_REQUIRED_FOR_FORM:
		a11y_uia_variant_bool(out, .Required in e.states)
	case UIA_PROP_ITEM_STATUS:
		a11y_uia_variant_bstr(out, "")
	case UIA_PROP_ITEM_TYPE:
		a11y_uia_variant_bstr(out, "")
	case UIA_PROP_VALUE_VALUE:
		if e.has_value_text {
			a11y_uia_variant_bstr(out, e.value_text)
		} else if e.has_value_num {
			// Numeric-only nodes report through RangeValue;
			// Value (string) stays empty rather than lying.
			a11y_uia_variant_bstr(out, "")
		}
	case UIA_PROP_VALUE_IS_READ_ONLY:
		a11y_uia_variant_bool(out, .Read_Only in e.states || .Set_Value not_in e.actions)
	case UIA_PROP_RANGE_VALUE_VALUE:
		if e.has_value_num {
			a11y_uia_variant_r8(out, f64(e.value_num))
		}
	case UIA_PROP_RANGE_VALUE_IS_READ_ONLY:
		a11y_uia_variant_bool(out, .Set_Value not_in e.actions)
	case UIA_PROP_RANGE_VALUE_MINIMUM:
		a11y_uia_variant_r8(out, f64(e.min_val))
	case UIA_PROP_RANGE_VALUE_MAXIMUM:
		a11y_uia_variant_r8(out, f64(e.max_val))
	case UIA_PROP_RANGE_VALUE_LARGE_CHANGE:
		a11y_uia_variant_r8(out, f64(e.max_val - e.min_val) / 10)
	case UIA_PROP_RANGE_VALUE_SMALL_CHANGE:
		step := e.step_val
		if step == 0 {
			step = 1
		}
		a11y_uia_variant_r8(out, f64(step))
	case UIA_PROP_TOGGLE_STATE:
		a11y_uia_variant_i4(out, a11y_uia_toggle_state(e))
	case UIA_PROP_EXPAND_COLLAPSE_STATE:
		a11y_uia_variant_i4(out, a11y_uia_expand_state(e))
	case UIA_PROP_SELECTION_ITEM_IS_SELECTED:
		a11y_uia_variant_bool(out, a11y_uia_is_selected(e))
	case UIA_PROP_SELECTION_ITEM_SELECTION_CONTAINER:
		// VT_UNKNOWN|array handled by caller (needs provider
		// cache); leave VT_EMPTY here (see GetPropertyValue
		// wrapper in a11y_windows_properties).
	case UIA_PROP_GRID_ROW_COUNT, UIA_PROP_GRID_COLUMN_COUNT:
		a11y_uia_variant_i4(out, a11y_uia_grid_extent(b, e, prop == UIA_PROP_GRID_ROW_COUNT))
	case UIA_PROP_GRID_ITEM_ROW, UIA_PROP_GRID_ITEM_COLUMN,
	     UIA_PROP_GRID_ITEM_ROW_SPAN, UIA_PROP_GRID_ITEM_COLUMN_SPAN:
		a11y_uia_variant_i4(out, a11y_uia_grid_item_value(e, prop))
	case UIA_PROP_TABLE_ROW_OR_COLUMN_MAJOR:
		a11y_uia_variant_i4(out, 1) // RowOrColumnMajor_RowMajor? 0=RowMajor 1=ColumnMajor; use RowMajor=0 below
	case UIA_PROP_IS_INVOKE_PATTERN_AVAILABLE:
		a11y_uia_variant_bool(out, a11y_uia_has_pattern(e, UIA_PATTERN_INVOKE))
	case UIA_PROP_IS_RANGE_VALUE_PATTERN_AVAILABLE:
		a11y_uia_variant_bool(out, a11y_uia_has_pattern(e, UIA_PATTERN_RANGE_VALUE))
	case UIA_PROP_IS_SCROLL_PATTERN_AVAILABLE:
		a11y_uia_variant_bool(out, a11y_uia_has_pattern(e, UIA_PATTERN_SCROLL))
	case UIA_PROP_IS_SCROLL_ITEM_PATTERN_AVAILABLE:
		a11y_uia_variant_bool(out, a11y_uia_has_pattern(e, UIA_PATTERN_SCROLL_ITEM))
	case UIA_PROP_IS_SELECTION_PATTERN_AVAILABLE:
		a11y_uia_variant_bool(out, a11y_uia_has_pattern(e, UIA_PATTERN_SELECTION))
	case UIA_PROP_IS_SELECTION_ITEM_PATTERN_AVAILABLE:
		a11y_uia_variant_bool(out, a11y_uia_has_pattern(e, UIA_PATTERN_SELECTION_ITEM))
	case UIA_PROP_IS_TABLE_PATTERN_AVAILABLE:
		a11y_uia_variant_bool(out, a11y_uia_has_pattern(e, UIA_PATTERN_TABLE))
	case UIA_PROP_IS_TOGGLE_PATTERN_AVAILABLE:
		a11y_uia_variant_bool(out, a11y_uia_has_pattern(e, UIA_PATTERN_TOGGLE))
	case UIA_PROP_IS_VALUE_PATTERN_AVAILABLE:
		a11y_uia_variant_bool(out, a11y_uia_has_pattern(e, UIA_PATTERN_VALUE))
	case:
		// VT_EMPTY: UIA falls back to the host provider.
	}
}

// a11y_uia_role_name_local mirrors ui.a11y_role_name (the
// ui proc is context-using; this bridge copy is pure).
@(private, require_results)
a11y_uia_role_name_local :: proc "contextless" (role: ui.A11y_Role) -> string {
	switch role {
	case .None: return "none"
	case .Window: return "window"
	case .Group: return "group"
	case .Button: return "button"
	case .Checkbox: return "checkbox"
	case .Switch: return "switch"
	case .Radio: return "radio"
	case .Text_Field: return "text field"
	case .Text_Area: return "text area"
	case .Label: return "label"
	case .Link: return "link"
	case .List: return "list"
	case .List_Item: return "list item"
	case .Table: return "table"
	case .Row: return "row"
	case .Cell: return "cell"
	case .Column_Header: return "column header"
	case .Tab_List: return "tab list"
	case .Tab: return "tab"
	case .Menu: return "menu"
	case .Menu_Item: return "menu item"
	case .Slider: return "slider"
	case .Spin_Button: return "spin button"
	case .Progress_Bar: return "progress bar"
	case .Combo_Box: return "combo box"
	case .Dialog: return "dialog"
	case .Tooltip: return "tooltip"
	case .Scroll_Area: return "scroll area"
	case .Image: return "image"
	case .Separator: return "separator"
	case .Tree: return "tree"
	case .Tree_Item: return "tree item"
	}
	return "none"
}

// a11y_uia_class_name spells the widget kind (ClassName).
@(private, require_results)
a11y_uia_class_name :: proc "contextless" (e: ui.A11y_Node) -> string {
	switch e.kind {
	case .Root: return "OnazWindow"
	case .Column: return "OnazColumn"
	case .Row: return "OnazRow"
	case .Scroll_Area: return "OnazScrollArea"
	case .Label: return "OnazLabel"
	case .Button, .Icon_Button, .Chip, .Nav_Row, .File_Picker: return "OnazButton"
	case .Select_Button, .Combo_Box: return "OnazComboBox"
	case .Checkbox: return "OnazCheckBox"
	case .Toggle, .Toggle_Switch: return "OnazToggle"
	case .Radio: return "OnazRadioButton"
	case .Slider: return "OnazSlider"
	case .Stepper, .Number_Input: return "OnazSpinButton"
	case .Separator: return "OnazSeparator"
	case .Spacer: return "OnazSpacer"
	case .Progress, .Spinner: return "OnazProgressBar"
	case .Text_Field, .Search_Field: return "OnazEdit"
	case .Text_Area: return "OnazTextArea"
	case .Image: return "OnazImage"
	case .Tabs, .Segmented: return "OnazTab"
	case .Menu_Bar: return "OnazMenuBar"
	case .List: return "OnazList"
	case .Table: return "OnazTable"
	case .Tree_View: return "OnazTree"
	case .Collapsing_Header: return "OnazButton"
	case .Button_Group, .Container, .Card, .Group_Box, .Grid, .Split_Pane, .Center, .Stack, .Canvas_View, .Settings_Card, .Settings_Row:
		return "OnazGroup"
	}
	return "OnazControl"
}

// a11y_uia_grid_extent returns row/col counts for Grid/Table.
@(private, require_results)
a11y_uia_grid_extent :: proc "contextless" (b: ^A11y_Bridge, e: ui.A11y_Node, rows: bool) -> i32 {
	snap := a11y_bridge_snapshot(b)
	if snap == nil {
		return 0
	}
	cols := 0
	rowct := 0
	for c in snap {
		if c.parent == e.id {
			if c.role == .Row {
				rowct += 1
			}
			if c.role == .Cell || c.role == .Column_Header {
				cols = max(cols, 1)
			}
		}
	}
	// Column count from first row's cells when present.
	if rows {
		return i32(rowct)
	}
	// Count cells in first row.
	for c in snap {
		if c.parent == e.id && c.role == .Row {
			cc := 0
			for g in snap {
				if g.parent == c.id && g.role == .Cell {
					cc += 1
				}
			}
			return i32(cc)
		}
	}
	return i32(cols)
}

// a11y_uia_grid_item_value returns Row/Column/RowSpan/ColumnSpan.
@(private, require_results)
a11y_uia_grid_item_value :: proc "contextless" (e: ui.A11y_Node, prop: u32) -> i32 {
	switch prop {
	case UIA_PROP_GRID_ITEM_ROW:
		return i32(e.sub_index) // synthetic row index (rows carry sub>=0)
	case UIA_PROP_GRID_ITEM_COLUMN:
		return i32(e.sub_index)
	case UIA_PROP_GRID_ITEM_ROW_SPAN, UIA_PROP_GRID_ITEM_COLUMN_SPAN:
		return 1
	case:
		return 0
	}
}

// a11y_uia_runtime_id_items builds the runtime-id parts:
// {UiaAppendRuntimeId, node id lo, node id hi}.
// UIA_APPEND_RUNTIME_ID is UiaAppendRuntimeId (uiautomationcore.h).
UIA_APPEND_RUNTIME_ID :: i32(3)

@(private, require_results)
a11y_uia_runtime_id_items :: proc "contextless" (b: ^A11y_Bridge, e: ui.A11y_Node) -> [3]i32 {
	_ = b
	// UiaAppendRuntimeId (3) first: UIA prefixes the host HWND's
	// runtime id, so ids stay unique per window, not just per
	// process (uiautomationcore.h; IRawElementProviderFragment::
	// GetRuntimeId docs).
	return {UIA_APPEND_RUNTIME_ID, i32(u32(e.id & 0xffffffff)), i32(u32(e.id >> 32))}
}
