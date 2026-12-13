#+build windows
// IDWriteTextAnalysisSource COM object for
// IDWriteFontFallback.MapCharacters. DirectWrite calls
// back into these procs while MapCharacters runs; the
// object holds a caller-owned UTF-16 buffer (not copied),
// allocates with the engine allocator, and frees itself
// when its refcount reaches zero. Engines are used from
// one thread at a time (same assumption as the Linux
// glyph cache), so the refcount is a plain counter.
package text

import "base:runtime"

import win "core:sys/windows"

// Dw_Analysis_Source is the callback object behind
// Dw_Text_Analysis_Source. Its first field is the vtable,
// as COM requires.
Dw_Analysis_Source :: struct {
	vtbl:      ^Dw_Text_Analysis_Source_Vtbl,
	refs:      i32,
	text:      [^]u16,
	len:       u32,
	rtl:       bool,
	allocator: runtime.Allocator,
}

@(private)
dw_analysis_source_vtbl := Dw_Text_Analysis_Source_Vtbl {
	query_interface = dw_source_query_interface,
	add_ref = dw_source_add_ref,
	release = dw_source_release,
	get_text_at_position = dw_source_text_at,
	get_text_before_position = dw_source_text_before,
	get_paragraph_reading_direction = dw_source_reading_direction,
	get_locale_name = dw_source_locale_name,
	get_number_substitution = dw_source_number_substitution,
}

// dw_make_analysis_source wraps text16 (caller-owned, must
// outlive the MapCharacters call) in a source object with
// refcount 1 allocated with allocator. Caller releases it
// once after the call.
@(private, require_results)
dw_make_analysis_source :: proc(text16: []u16, rtl: bool, allocator: runtime.Allocator) -> (^Dw_Analysis_Source, Error) {
	obj, merr := new(Dw_Analysis_Source, allocator)
	if merr != nil {
		return nil, merr
	}
	obj.vtbl = &dw_analysis_source_vtbl
	obj.refs = 1
	if len(text16) > 0 {
		obj.text = raw_data(text16)
		obj.len = u32(len(text16))
	}
	obj.rtl = rtl
	obj.allocator = allocator
	return obj, nil
}

// dw_source_iface views the object as its COM interface.
@(private)
dw_source_iface :: proc(obj: ^Dw_Analysis_Source) -> ^Dw_Text_Analysis_Source {
	return cast(^Dw_Text_Analysis_Source)rawptr(obj)
}

dw_source_query_interface :: proc "system" (this: ^Dw_Text_Analysis_Source, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT {
	if ppv_object == nil {
		return DW_E_INVALIDARG
	}
	ppv_object^ = nil
	obj := cast(^Dw_Analysis_Source)rawptr(this)
	if obj == nil {
		return DW_E_INVALIDARG
	}
	if dw_guid_eq(riid, &Dw_IID_TextAnalysisSource) || dw_guid_eq(riid, win.IUnknown_UUID) {
		ppv_object^ = rawptr(this)
		obj.refs += 1
		return DW_S_OK
	}
	return DW_E_NOINTERFACE
}

dw_source_add_ref :: proc "system" (this: ^Dw_Text_Analysis_Source) -> win.ULONG {
	obj := cast(^Dw_Analysis_Source)rawptr(this)
	if obj == nil {
		return 0
	}
	obj.refs += 1
	return win.ULONG(obj.refs)
}

dw_source_release :: proc "system" (this: ^Dw_Text_Analysis_Source) -> win.ULONG {
	context = runtime.default_context()
	obj := cast(^Dw_Analysis_Source)rawptr(this)
	if obj == nil {
		return 0
	}
	obj.refs -= 1
	refs := obj.refs
	if refs <= 0 {
		alloc := obj.allocator
		free(obj, alloc)
		return 0
	}
	return win.ULONG(refs)
}

// dw_source_text_at returns the text starting at position
// (the whole remainder; a valid answer for MapCharacters).
dw_source_text_at :: proc "system" (this: ^Dw_Text_Analysis_Source, position: u32, text: ^rawptr, text_len: ^u32) -> win.HRESULT {
	if text == nil || text_len == nil {
		return DW_E_INVALIDARG
	}
	obj := cast(^Dw_Analysis_Source)rawptr(this)
	text^ = nil
	text_len^ = 0
	if obj == nil || position >= obj.len {
		return DW_S_OK
	}
	text^ = rawptr(&obj.text[position])
	text_len^ = obj.len - position
	return DW_S_OK
}

// dw_source_text_before returns the text before position
// starting at 0 (a valid substring ending at position).
dw_source_text_before :: proc "system" (this: ^Dw_Text_Analysis_Source, position: u32, text: ^rawptr, text_len: ^u32) -> win.HRESULT {
	if text == nil || text_len == nil {
		return DW_E_INVALIDARG
	}
	obj := cast(^Dw_Analysis_Source)rawptr(this)
	text^ = nil
	text_len^ = 0
	if obj == nil || position == 0 || obj.len == 0 {
		return DW_S_OK
	}
	n := position
	if n > obj.len {
		n = obj.len
	}
	text^ = rawptr(obj.text)
	text_len^ = n
	return DW_S_OK
}

dw_source_reading_direction :: proc "system" (this: ^Dw_Text_Analysis_Source) -> u32 {
	obj := cast(^Dw_Analysis_Source)rawptr(this)
	if obj != nil && obj.rtl {
		return 1 // DWRITE_READING_DIRECTION_RIGHT_TO_LEFT
	}
	return 0
}

dw_source_locale_name :: proc "system" (this: ^Dw_Text_Analysis_Source, position: u32, text_len: ^u32, locale: ^rawptr) -> win.HRESULT {
	_ = this
	_ = position
	if text_len == nil || locale == nil {
		return DW_E_INVALIDARG
	}
	text_len^ = 0
	locale^ = nil
	return DW_S_OK
}

dw_source_number_substitution :: proc "system" (this: ^Dw_Text_Analysis_Source, position: u32, text_len: ^u32, substitution: ^rawptr) -> win.HRESULT {
	_ = this
	_ = position
	if text_len == nil || substitution == nil {
		return DW_E_INVALIDARG
	}
	text_len^ = 0
	substitution^ = nil
	return DW_S_OK
}
