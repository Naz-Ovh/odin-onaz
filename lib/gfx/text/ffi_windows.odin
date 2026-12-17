#+build windows
// DirectWrite bindings missing from core:sys/windows and
// vendor:directx (both checked: no IDWrite* bindings exist;
// only a winerror mention of DWRITE in /usr/local/Odin/core).
// Vtable orders and GUIDs are taken from the mingw-w64
// dwrite.h / dwrite_2.h / dwrite_3.h interface definitions,
// which match the Windows SDK headers. Only the interfaces
// and methods the text backend calls are given typed fields;
// wider interfaces (IDWriteFactory2/5, IDWriteFontFace2/3)
// use rawptr padding up to the first typed method, whose
// index is asserted in text_windows_test.odin. Selecting
// the backend is compile-time (this file is windows-only);
// these vtables are the COM ABI, not a dispatch table.
package text

import win "core:sys/windows"

foreign import dw_dwrite "system:DWrite.lib"

@(default_calling_convention = "system")
foreign dw_dwrite {
	DWriteCreateFactory :: proc(factory_type: u32, iid: win.REFIID, factory: ^rawptr) -> win.HRESULT ---
}

DW_FACTORY_TYPE_SHARED :: u32(0)
DW_RENDERING_MODE_DEFAULT :: u32(0)
DW_RENDERING_MODE_OUTLINE :: u32(6)
DW_MEASURING_MODE_NATURAL :: u32(0)
DW_TEXTURE_ALIASED_1X1 :: u32(0)
DW_FONT_STYLE_NORMAL :: u32(0)
DW_FONT_STYLE_OBLIQUE :: u32(1)
DW_FONT_STYLE_ITALIC :: u32(2)
DW_FONT_STRETCH_NORMAL :: u32(5)
DW_FONT_SIMULATIONS_NONE :: u32(0)
DW_SCRIPT_SHAPES_DEFAULT :: u32(0)
DW_PALETTE_DEFAULT_INDEX :: u32(0xFFFF_FFFF)
DW_S_OK :: win.HRESULT(0)
DW_E_NOINTERFACE :: win.HRESULT(-2147467262) // 0x80004002
DW_E_INVALIDARG :: win.HRESULT(-2147024809) // 0x80070057

Dw_IID_Factory := win.GUID{0xb859ee5a, 0xd838, 0x4b5b, {0xa2, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48}}
Dw_IID_Factory2 := win.GUID{0x0439fc60, 0xca44, 0x4994, {0x8d, 0xee, 0x3a, 0x9a, 0xf7, 0xb7, 0x32, 0xec}}
Dw_IID_Factory5 := win.GUID{0x958db99a, 0xbe2a, 0x4f09, {0xaf, 0x7d, 0x65, 0x18, 0x98, 0x03, 0xd1, 0xd3}}
Dw_IID_FontFace2 := win.GUID{0xd8b768ff, 0x64bc, 0x4e66, {0x98, 0x2b, 0xec, 0x8e, 0x87, 0xf6, 0x93, 0xf7}}
Dw_IID_FontFace3 := win.GUID{0xd37d7598, 0x09be, 0x4222, {0xa2, 0x36, 0x20, 0x81, 0x34, 0x1c, 0xc1, 0xf2}}
Dw_IID_FontFallback := win.GUID{0xefa008f9, 0xf7a1, 0x48bf, {0xb0, 0x5c, 0xf2, 0x24, 0x71, 0x3c, 0xc0, 0xff}}
Dw_IID_InMemoryFontFileLoader := win.GUID{0xdc102f47, 0xa12d, 0x4b1c, {0x82, 0x2d, 0x9e, 0x11, 0x7e, 0x33, 0x04, 0x3f}}
Dw_IID_TextAnalysisSource := win.GUID{0x688e1a58, 0x5094, 0x47c8, {0xad, 0xc8, 0xfb, 0xce, 0xa6, 0x0a, 0xe9, 0x2b}}
Dw_IID_FontFileLoader := win.GUID{0x727cad4e, 0xd6af, 0x4c9e, {0x8a, 0x08, 0xd6, 0x95, 0xb1, 0x1c, 0xaa, 0x49}}

// dw_hr_ok reports a non-negative HRESULT (S_OK and S_FALSE).
dw_hr_ok :: proc "contextless" (hr: win.HRESULT) -> bool {
	return i32(hr) >= 0
}

// dw_tag packs an OpenType four-character tag little-endian
// (the DWRITE_MAKE_OPENTYPE_TAG macro form).
dw_tag :: proc "contextless" (a, b, c, d: u8) -> u32 {
	return u32(a) | u32(b) << 8 | u32(c) << 16 | u32(d) << 24
}

// dw_bool converts a bool to a Win32 BOOL.
dw_bool :: proc "contextless" (v: bool) -> win.BOOL {
	return win.BOOL(true) if v else win.BOOL(false)
}

// dw_guid_eq compares two GUIDs field by field.
dw_guid_eq :: proc "contextless" (a, b: ^win.GUID) -> bool {
	if a == nil || b == nil {
		return false
	}
	if a.Data1 != b.Data1 || a.Data2 != b.Data2 || a.Data3 != b.Data3 {
		return false
	}
	for i := 0; i < 8; i += 1 {
		if a.Data4[i] != b.Data4[i] {
			return false
		}
	}
	return true
}

// DWRITE_FONT_METRICS (design units).
Dw_Font_Metrics :: struct {
	design_units_per_em:      u16,
	ascent:                   u16,
	descent:                  u16,
	line_gap:                 i16,
	cap_height:               u16,
	x_height:                 u16,
	underline_position:       i16,
	underline_thickness:      u16,
	strikethrough_position:   i16,
	strikethrough_thickness:  u16,
}
// DWRITE_GLYPH_METRICS (design units).
Dw_Glyph_Metrics :: struct {
	left_side_bearing:   i32,
	advance_width:       u32,
	right_side_bearing:  i32,
	top_side_bearing:    i32,
	advance_height:      u32,
	bottom_side_bearing: i32,
	vertical_origin_y:   i32,
}
// DWRITE_GLYPH_OFFSET (DIPs at the run em size).
Dw_Glyph_Offset :: struct {
	advance_offset:   f32,
	ascender_offset:  f32,
}
// DWRITE_MATRIX.
Dw_Matrix :: struct {
	m11, m12, m21, m22, dx, dy: f32,
}
// DWRITE_SCRIPT_ANALYSIS.
Dw_Script_Analysis :: struct {
	script: u16,
	shapes: u32,
}
// DWRITE_COLOR_F (D3DCOLORVALUE, non-premultiplied floats).
Dw_Color_F :: struct {
	r, g, b, a: f32,
}
// DWRITE_GLYPH_RUN.
Dw_Glyph_Run :: struct {
	font_face:      ^Dw_Font_Face,
	font_em_size:   f32,
	glyph_count:    u32,
	glyph_indices:  [^]u16,
	glyph_advances: [^]f32,
	glyph_offsets:  [^]Dw_Glyph_Offset,
	is_sideways:    win.BOOL,
	bidi_level:     u32,
}
// DWRITE_GLYPH_RUN_DESCRIPTION.
Dw_Glyph_Run_Description :: struct {
	locale_name:   [^]u16,
	str:           [^]u16,
	string_length: u32,
	cluster_map:   [^]u16,
	text_position: u32,
}
// DWRITE_COLOR_GLYPH_RUN.
Dw_Color_Glyph_Run :: struct {
	glyph_run:            Dw_Glyph_Run,
	glyph_run_description: ^Dw_Glyph_Run_Description,
	baseline_origin_x:    f32,
	baseline_origin_y:    f32,
	run_color:            Dw_Color_F,
	palette_index:        u16,
}
// DWRITE_FONT_FEATURE.
Dw_Font_Feature :: struct {
	name_tag:  u32,
	parameter: u32,
}
// DWRITE_TYPOGRAPHIC_FEATURES.
Dw_Typographic_Features :: struct {
	features:      ^Dw_Font_Feature,
	feature_count: u32,
}

// Forward interface shells: only the vtable pointer matters
// for the typed fields below; unused interfaces stay opaque.
Dw_Rendering_Params :: struct {
	vtbl: ^Dw_Rendering_Params_Vtbl,
}
Dw_Rendering_Params_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_Rendering_Params, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_Rendering_Params) -> win.ULONG,
	release:         proc "system" (this: ^Dw_Rendering_Params) -> win.ULONG,
}
Dw_Font_Collection_Loader :: struct {
	vtbl: ^Dw_Font_Collection_Loader_Vtbl,
}
Dw_Font_Collection_Loader_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_Font_Collection_Loader, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_Font_Collection_Loader) -> win.ULONG,
	release:         proc "system" (this: ^Dw_Font_Collection_Loader) -> win.ULONG,
}
Dw_Font_File_Loader :: struct {
	vtbl: ^Dw_Font_File_Loader_Vtbl,
}
Dw_Font_File_Loader_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_Font_File_Loader, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_Font_File_Loader) -> win.ULONG,
	release:         proc "system" (this: ^Dw_Font_File_Loader) -> win.ULONG,
	create_stream_from_key: proc "system" (this: ^Dw_Font_File_Loader, key: rawptr, key_size: u32, stream: ^rawptr) -> win.HRESULT,
}

// IDWriteFactory (vtable order from dwrite.h, 24 entries).
Dw_Factory :: struct {
	vtbl: ^Dw_Factory_Vtbl,
}
Dw_Factory_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_Factory, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_Factory) -> win.ULONG,
	release:         proc "system" (this: ^Dw_Factory) -> win.ULONG,
	get_system_font_collection: proc "system" (this: ^Dw_Factory, collection: ^^Dw_Font_Collection, check_for_updates: win.BOOL) -> win.HRESULT,
	create_custom_font_collection: proc "system" (this: ^Dw_Factory, loader: ^Dw_Font_Collection_Loader, key: rawptr, key_size: u32, collection: ^^Dw_Font_Collection) -> win.HRESULT,
	register_font_collection_loader: proc "system" (this: ^Dw_Factory, loader: ^Dw_Font_Collection_Loader) -> win.HRESULT,
	unregister_font_collection_loader: proc "system" (this: ^Dw_Factory, loader: ^Dw_Font_Collection_Loader) -> win.HRESULT,
	create_font_file_reference: proc "system" (this: ^Dw_Factory, path: [^]u16, write_time: ^win.FILETIME, font_file: ^^Dw_Font_File) -> win.HRESULT,
	create_custom_font_file_reference: proc "system" (this: ^Dw_Factory, reference_key: rawptr, key_size: u32, loader: ^Dw_Font_File_Loader, font_file: ^^Dw_Font_File) -> win.HRESULT,
	create_font_face: proc "system" (this: ^Dw_Factory, face_type: u32, files_number: u32, font_files: [^]^Dw_Font_File, index: u32, sim_flags: u32, font_face: ^^Dw_Font_Face) -> win.HRESULT,
	create_rendering_params: proc "system" (this: ^Dw_Factory, params: ^^Dw_Rendering_Params) -> win.HRESULT,
	create_monitor_rendering_params: proc "system" (this: ^Dw_Factory, monitor: win.HMONITOR, params: ^^Dw_Rendering_Params) -> win.HRESULT,
	create_custom_rendering_params: proc "system" (this: ^Dw_Factory, gamma: f32, enhanced_contrast: f32, cleartype_level: f32, geometry: u32, mode: u32, params: ^^Dw_Rendering_Params) -> win.HRESULT,
	register_font_file_loader: proc "system" (this: ^Dw_Factory, loader: ^Dw_Font_File_Loader) -> win.HRESULT,
	unregister_font_file_loader: proc "system" (this: ^Dw_Factory, loader: ^Dw_Font_File_Loader) -> win.HRESULT,
	create_text_format: proc "system" (this: ^Dw_Factory, family_name: [^]u16, collection: ^Dw_Font_Collection, weight: u32, style: u32, stretch: u32, size: f32, locale: [^]u16, format: ^rawptr) -> win.HRESULT,
	create_typography: proc "system" (this: ^Dw_Factory, typography: ^rawptr) -> win.HRESULT,
	get_gdi_interop: proc "system" (this: ^Dw_Factory, gdi_interop: ^rawptr) -> win.HRESULT,
	create_text_layout: proc "system" (this: ^Dw_Factory, str: [^]u16, str_len: u32, format: rawptr, max_width: f32, max_height: f32, layout: ^rawptr) -> win.HRESULT,
	create_gdi_compatible_text_layout: proc "system" (this: ^Dw_Factory, str: [^]u16, str_len: u32, format: rawptr, layout_width: f32, layout_height: f32, pixels_per_dip: f32, transform: ^Dw_Matrix, use_gdi_natural: win.BOOL, layout: ^rawptr) -> win.HRESULT,
	create_ellipsis_trimming_sign: proc "system" (this: ^Dw_Factory, format: rawptr, trimming_sign: ^rawptr) -> win.HRESULT,
	create_text_analyzer: proc "system" (this: ^Dw_Factory, analyzer: ^^Dw_Text_Analyzer) -> win.HRESULT,
	create_number_substitution: proc "system" (this: ^Dw_Factory, method: u32, locale: [^]u16, ignore_user_override: win.BOOL, substitution: ^rawptr) -> win.HRESULT,
	create_glyph_run_analysis: proc "system" (this: ^Dw_Factory, glyph_run: ^Dw_Glyph_Run, pixels_per_dip: f32, transform: ^Dw_Matrix, rendering_mode: u32, measuring_mode: u32, baseline_x: f32, baseline_y: f32, analysis: ^^Dw_Glyph_Run_Analysis) -> win.HRESULT,
}

// IDWriteFactory2 view: the first 26 slots are the factory +
// factory1 layouts (kept as padding; release through the
// Dw_Factory view). Typed methods start at index 26.
Dw_Factory2 :: struct {
	vtbl: ^Dw_Factory2_Vtbl,
}
Dw_Factory2_Vtbl :: struct {
	_pad_0: [26]rawptr,
	get_system_font_fallback: proc "system" (this: ^Dw_Factory2, fallback: ^^Dw_Font_Fallback) -> win.HRESULT,
	_pad_1: rawptr, // CreateFontFallbackBuilder (27)
	translate_color_glyph_run: proc "system" (this: ^Dw_Factory2, origin_x: f32, origin_y: f32, run: ^Dw_Glyph_Run, run_descr: ^Dw_Glyph_Run_Description, mode: u32, transform: ^Dw_Matrix, palette_index: u32, color_layers: ^^Dw_Color_Glyph_Run_Enumerator) -> win.HRESULT,
}

// IDWriteFactory5 view: CreateInMemoryFontFileLoader is
// slot 44 in the full factory vtable (dwrite_3.h).
Dw_Factory5 :: struct {
	vtbl: ^Dw_Factory5_Vtbl,
}
Dw_Factory5_Vtbl :: struct {
	_pad_0: [44]rawptr,
	create_in_memory_font_file_loader: proc "system" (this: ^Dw_Factory5, loader: ^^Dw_In_Memory_Font_File_Loader) -> win.HRESULT,
}

// IDWriteInMemoryFontFileLoader (extends IDWriteFontFileLoader).
Dw_In_Memory_Font_File_Loader :: struct {
	vtbl: ^Dw_In_Memory_Font_File_Loader_Vtbl,
}
Dw_In_Memory_Font_File_Loader_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_In_Memory_Font_File_Loader, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_In_Memory_Font_File_Loader) -> win.ULONG,
	release:         proc "system" (this: ^Dw_In_Memory_Font_File_Loader) -> win.ULONG,
	create_stream_from_key: proc "system" (this: ^Dw_In_Memory_Font_File_Loader, key: rawptr, key_size: u32, stream: ^rawptr) -> win.HRESULT,
	create_in_memory_font_file_reference: proc "system" (this: ^Dw_In_Memory_Font_File_Loader, factory: ^Dw_Factory, data: rawptr, data_size: u32, owner: rawptr, font_file: ^^Dw_Font_File) -> win.HRESULT,
	get_file_count: proc "system" (this: ^Dw_In_Memory_Font_File_Loader) -> u32,
}

// IDWriteFontCollection.
Dw_Font_Collection :: struct {
	vtbl: ^Dw_Font_Collection_Vtbl,
}
Dw_Font_Collection_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_Font_Collection, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_Font_Collection) -> win.ULONG,
	release:         proc "system" (this: ^Dw_Font_Collection) -> win.ULONG,
	get_font_family_count: proc "system" (this: ^Dw_Font_Collection) -> u32,
	get_font_family: proc "system" (this: ^Dw_Font_Collection, index: u32, family: ^^Dw_Font_Family) -> win.HRESULT,
	find_family_name: proc "system" (this: ^Dw_Font_Collection, name: [^]u16, index: ^u32, exists: ^win.BOOL) -> win.HRESULT,
	get_font_from_font_face: proc "system" (this: ^Dw_Font_Collection, face: ^Dw_Font_Face, font: ^^Dw_Font) -> win.HRESULT,
}

// IDWriteFontFamily (IDWriteFontList methods first).
Dw_Font_Family :: struct {
	vtbl: ^Dw_Font_Family_Vtbl,
}
Dw_Font_Family_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_Font_Family, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_Font_Family) -> win.ULONG,
	release:         proc "system" (this: ^Dw_Font_Family) -> win.ULONG,
	get_font_collection: proc "system" (this: ^Dw_Font_Family, collection: ^^Dw_Font_Collection) -> win.HRESULT,
	get_font_count: proc "system" (this: ^Dw_Font_Family) -> u32,
	get_font: proc "system" (this: ^Dw_Font_Family, index: u32, font: ^^Dw_Font) -> win.HRESULT,
	get_family_names: proc "system" (this: ^Dw_Font_Family, names: ^^Dw_Localized_Strings) -> win.HRESULT,
	get_first_matching_font: proc "system" (this: ^Dw_Font_Family, weight: u32, stretch: u32, style: u32, font: ^^Dw_Font) -> win.HRESULT,
	get_matching_fonts: proc "system" (this: ^Dw_Font_Family, weight: u32, stretch: u32, style: u32, fonts: ^rawptr) -> win.HRESULT,
}

// IDWriteFont.
Dw_Font :: struct {
	vtbl: ^Dw_Font_Vtbl,
}
Dw_Font_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_Font, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_Font) -> win.ULONG,
	release:         proc "system" (this: ^Dw_Font) -> win.ULONG,
	get_font_family: proc "system" (this: ^Dw_Font, family: ^^Dw_Font_Family) -> win.HRESULT,
	get_weight: proc "system" (this: ^Dw_Font) -> u32,
	get_stretch: proc "system" (this: ^Dw_Font) -> u32,
	get_style: proc "system" (this: ^Dw_Font) -> u32,
	is_symbol_font: proc "system" (this: ^Dw_Font) -> win.BOOL,
	get_face_names: proc "system" (this: ^Dw_Font, names: ^^Dw_Localized_Strings) -> win.HRESULT,
	get_informational_strings: proc "system" (this: ^Dw_Font, string_id: u32, strings: ^^Dw_Localized_Strings, exists: ^win.BOOL) -> win.HRESULT,
	get_simulations: proc "system" (this: ^Dw_Font) -> u32,
	get_metrics: proc "system" (this: ^Dw_Font, metrics: ^Dw_Font_Metrics),
	has_character: proc "system" (this: ^Dw_Font, value: u32, exists: ^win.BOOL) -> win.HRESULT,
	create_font_face: proc "system" (this: ^Dw_Font, face: ^^Dw_Font_Face) -> win.HRESULT,
}

// IDWriteFontFace.
Dw_Font_Face :: struct {
	vtbl: ^Dw_Font_Face_Vtbl,
}
Dw_Font_Face_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_Font_Face, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_Font_Face) -> win.ULONG,
	release:         proc "system" (this: ^Dw_Font_Face) -> win.ULONG,
	get_type: proc "system" (this: ^Dw_Font_Face) -> u32,
	get_files: proc "system" (this: ^Dw_Font_Face, number_of_files: ^u32, font_files: [^]^Dw_Font_File) -> win.HRESULT,
	get_index: proc "system" (this: ^Dw_Font_Face) -> u32,
	get_simulations: proc "system" (this: ^Dw_Font_Face) -> u32,
	is_symbol_font: proc "system" (this: ^Dw_Font_Face) -> win.BOOL,
	get_metrics: proc "system" (this: ^Dw_Font_Face, metrics: ^Dw_Font_Metrics),
	get_glyph_count: proc "system" (this: ^Dw_Font_Face) -> u16,
	get_design_glyph_metrics: proc "system" (this: ^Dw_Font_Face, glyph_indices: [^]u16, glyph_count: u32, metrics: [^]Dw_Glyph_Metrics, is_sideways: win.BOOL) -> win.HRESULT,
	get_glyph_indices: proc "system" (this: ^Dw_Font_Face, codepoints: [^]u32, count: u32, glyph_indices: [^]u16) -> win.HRESULT,
	try_get_font_table: proc "system" (this: ^Dw_Font_Face, table_tag: u32, table_data: ^rawptr, table_size: ^u32, ctx: ^rawptr, exists: ^win.BOOL) -> win.HRESULT,
	release_font_table: proc "system" (this: ^Dw_Font_Face, table_context: rawptr),
	get_glyph_run_outline: proc "system" (this: ^Dw_Font_Face, em_size: f32, glyph_indices: [^]u16, glyph_advances: [^]f32, glyph_offsets: [^]Dw_Glyph_Offset, glyph_count: u32, is_sideways: win.BOOL, is_rtl: win.BOOL, geometry_sink: rawptr) -> win.HRESULT,
	get_recommended_rendering_mode: proc "system" (this: ^Dw_Font_Face, em_size: f32, pixels_per_dip: f32, measuring_mode: u32, params: ^Dw_Rendering_Params, rendering_mode: ^u32) -> win.HRESULT,
	get_gdi_compatible_metrics: proc "system" (this: ^Dw_Font_Face, em_size: f32, pixels_per_dip: f32, transform: ^Dw_Matrix, metrics: ^Dw_Font_Metrics) -> win.HRESULT,
	get_gdi_compatible_glyph_metrics: proc "system" (this: ^Dw_Font_Face, em_size: f32, pixels_per_dip: f32, transform: ^Dw_Matrix, use_gdi_natural: win.BOOL, glyph_indices: [^]u16, glyph_count: u32, metrics: [^]Dw_Glyph_Metrics, is_sideways: win.BOOL) -> win.HRESULT,
}

// IDWriteFontFace2 view: IsColorFont is slot 30.
Dw_Font_Face2 :: struct {
	vtbl: ^Dw_Font_Face2_Vtbl,
}
Dw_Font_Face2_Vtbl :: struct {
	_pad_0: [30]rawptr,
	is_color_font: proc "system" (this: ^Dw_Font_Face2) -> win.BOOL,
}

// IDWriteFontFace3 view: GetWeight is slot 37, GetStyle 39,
// GetFamilyNames 40 (slots 35/36 are reference/panose).
Dw_Font_Face3 :: struct {
	vtbl: ^Dw_Font_Face3_Vtbl,
}
Dw_Font_Face3_Vtbl :: struct {
	_pad_0: [37]rawptr,
	get_weight: proc "system" (this: ^Dw_Font_Face3) -> u32,
	_pad_1: rawptr, // GetStretch (38)
	get_style: proc "system" (this: ^Dw_Font_Face3) -> u32,
	get_family_names: proc "system" (this: ^Dw_Font_Face3, names: ^^Dw_Localized_Strings) -> win.HRESULT,
}

// IDWriteLocalizedStrings.
Dw_Localized_Strings :: struct {
	vtbl: ^Dw_Localized_Strings_Vtbl,
}
Dw_Localized_Strings_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_Localized_Strings, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_Localized_Strings) -> win.ULONG,
	release:         proc "system" (this: ^Dw_Localized_Strings) -> win.ULONG,
	get_count: proc "system" (this: ^Dw_Localized_Strings) -> u32,
	find_locale_name: proc "system" (this: ^Dw_Localized_Strings, locale_name: [^]u16, index: ^u32, exists: ^win.BOOL) -> win.HRESULT,
	get_locale_name_length: proc "system" (this: ^Dw_Localized_Strings, index: u32, length: ^u32) -> win.HRESULT,
	get_locale_name: proc "system" (this: ^Dw_Localized_Strings, index: u32, locale_name: [^]u16, size: u32) -> win.HRESULT,
	get_string_length: proc "system" (this: ^Dw_Localized_Strings, index: u32, length: ^u32) -> win.HRESULT,
	get_string: proc "system" (this: ^Dw_Localized_Strings, index: u32, buffer: [^]u16, size: u32) -> win.HRESULT,
}

// IDWriteFontFile.
Dw_Font_File :: struct {
	vtbl: ^Dw_Font_File_Vtbl,
}
Dw_Font_File_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_Font_File, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_Font_File) -> win.ULONG,
	release:         proc "system" (this: ^Dw_Font_File) -> win.ULONG,
	get_reference_key: proc "system" (this: ^Dw_Font_File, key: ^rawptr, key_size: ^u32) -> win.HRESULT,
	get_loader: proc "system" (this: ^Dw_Font_File, loader: ^^Dw_Font_File_Loader) -> win.HRESULT,
	analyze: proc "system" (this: ^Dw_Font_File, is_supported_fonttype: ^win.BOOL, file_type: ^u32, face_type: ^u32, faces_num: ^u32) -> win.HRESULT,
}

// IDWriteTextAnalyzer.
Dw_Text_Analyzer :: struct {
	vtbl: ^Dw_Text_Analyzer_Vtbl,
}
Dw_Text_Analyzer_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_Text_Analyzer, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_Text_Analyzer) -> win.ULONG,
	release:         proc "system" (this: ^Dw_Text_Analyzer) -> win.ULONG,
	analyze_script: proc "system" (this: ^Dw_Text_Analyzer, source: ^Dw_Text_Analysis_Source, position: u32, length: u32, sink: rawptr) -> win.HRESULT,
	analyze_bidi: proc "system" (this: ^Dw_Text_Analyzer, source: ^Dw_Text_Analysis_Source, position: u32, length: u32, sink: rawptr) -> win.HRESULT,
	analyze_number_substitution: proc "system" (this: ^Dw_Text_Analyzer, source: ^Dw_Text_Analysis_Source, position: u32, length: u32, sink: rawptr) -> win.HRESULT,
	analyze_line_breakpoints: proc "system" (this: ^Dw_Text_Analyzer, source: ^Dw_Text_Analysis_Source, position: u32, length: u32, sink: rawptr) -> win.HRESULT,
	get_glyphs: proc "system" (this: ^Dw_Text_Analyzer, text: [^]u16, length: u32, font_face: ^Dw_Font_Face, is_sideways: win.BOOL, is_rtl: win.BOOL, analysis: ^Dw_Script_Analysis, locale: [^]u16, substitution: rawptr, features: [^]^Dw_Typographic_Features, feature_range_len: [^]u32, feature_ranges: u32, max_glyph_count: u32, cluster_map: [^]u16, text_props: [^]u16, glyph_indices: [^]u16, glyph_props: [^]u16, actual_glyph_count: ^u32) -> win.HRESULT,
	get_glyph_placements: proc "system" (this: ^Dw_Text_Analyzer, text: [^]u16, cluster_map: [^]u16, props: [^]u16, text_len: u32, glyph_indices: [^]u16, glyph_props: [^]u16, glyph_count: u32, font_face: ^Dw_Font_Face, font_em_size: f32, is_sideways: win.BOOL, is_rtl: win.BOOL, analysis: ^Dw_Script_Analysis, locale: [^]u16, features: [^]^Dw_Typographic_Features, feature_range_len: [^]u32, feature_ranges: u32, glyph_advances: [^]f32, glyph_offsets: [^]Dw_Glyph_Offset) -> win.HRESULT,
	get_gdi_compatible_glyph_placements: proc "system" (this: ^Dw_Text_Analyzer, text: [^]u16, cluster_map: [^]u16, props: [^]u16, text_len: u32, glyph_indices: [^]u16, glyph_props: [^]u16, glyph_count: u32, font_face: ^Dw_Font_Face, font_em_size: f32, pixels_per_dip: f32, transform: ^Dw_Matrix, use_gdi_natural: win.BOOL, is_sideways: win.BOOL, is_rtl: win.BOOL, analysis: ^Dw_Script_Analysis, locale: [^]u16, features: [^]^Dw_Typographic_Features, feature_range_len: [^]u32, feature_ranges: u32, glyph_advances: [^]f32, glyph_offsets: [^]Dw_Glyph_Offset) -> win.HRESULT,
}

// IDWriteGlyphRunAnalysis.
Dw_Glyph_Run_Analysis :: struct {
	vtbl: ^Dw_Glyph_Run_Analysis_Vtbl,
}
Dw_Glyph_Run_Analysis_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_Glyph_Run_Analysis, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_Glyph_Run_Analysis) -> win.ULONG,
	release:         proc "system" (this: ^Dw_Glyph_Run_Analysis) -> win.ULONG,
	get_alpha_texture_bounds: proc "system" (this: ^Dw_Glyph_Run_Analysis, texture_type: u32, bounds: ^win.RECT) -> win.HRESULT,
	create_alpha_texture: proc "system" (this: ^Dw_Glyph_Run_Analysis, texture_type: u32, bounds: ^win.RECT, alpha_values: ^u8, buffer_size: u32) -> win.HRESULT,
	get_alpha_blend_params: proc "system" (this: ^Dw_Glyph_Run_Analysis, rendering_params: ^Dw_Rendering_Params, blend_gamma: ^f32, blend_enhanced_contrast: ^f32, blend_clear_type_level: ^f32) -> win.HRESULT,
}

// IDWriteFontFallback.
Dw_Font_Fallback :: struct {
	vtbl: ^Dw_Font_Fallback_Vtbl,
}
Dw_Font_Fallback_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_Font_Fallback, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_Font_Fallback) -> win.ULONG,
	release:         proc "system" (this: ^Dw_Font_Fallback) -> win.ULONG,
	map_characters: proc "system" (this: ^Dw_Font_Fallback, source: ^Dw_Text_Analysis_Source, position: u32, length: u32, base_collection: ^Dw_Font_Collection, base_family_name: [^]u16, base_weight: u32, base_style: u32, base_stretch: u32, mapped_length: ^u32, mapped_font: ^^Dw_Font, scale: ^f32) -> win.HRESULT,
}

// IDWriteTextAnalysisSource (implemented by this package
// for MapCharacters; see analysis_source_windows.odin).
Dw_Text_Analysis_Source :: struct {
	vtbl: ^Dw_Text_Analysis_Source_Vtbl,
}
Dw_Text_Analysis_Source_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_Text_Analysis_Source, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_Text_Analysis_Source) -> win.ULONG,
	release:         proc "system" (this: ^Dw_Text_Analysis_Source) -> win.ULONG,
	get_text_at_position: proc "system" (this: ^Dw_Text_Analysis_Source, position: u32, text: ^rawptr, text_len: ^u32) -> win.HRESULT,
	get_text_before_position: proc "system" (this: ^Dw_Text_Analysis_Source, position: u32, text: ^rawptr, text_len: ^u32) -> win.HRESULT,
	get_paragraph_reading_direction: proc "system" (this: ^Dw_Text_Analysis_Source) -> u32,
	get_locale_name: proc "system" (this: ^Dw_Text_Analysis_Source, position: u32, text_len: ^u32, locale: ^rawptr) -> win.HRESULT,
	get_number_substitution: proc "system" (this: ^Dw_Text_Analysis_Source, position: u32, text_len: ^u32, substitution: ^rawptr) -> win.HRESULT,
}

// IDWriteColorGlyphRunEnumerator.
Dw_Color_Glyph_Run_Enumerator :: struct {
	vtbl: ^Dw_Color_Glyph_Run_Enumerator_Vtbl,
}
Dw_Color_Glyph_Run_Enumerator_Vtbl :: struct {
	query_interface: proc "system" (this: ^Dw_Color_Glyph_Run_Enumerator, riid: win.REFIID, ppv_object: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: ^Dw_Color_Glyph_Run_Enumerator) -> win.ULONG,
	release:         proc "system" (this: ^Dw_Color_Glyph_Run_Enumerator) -> win.ULONG,
	move_next: proc "system" (this: ^Dw_Color_Glyph_Run_Enumerator, has_run: ^win.BOOL) -> win.HRESULT,
	get_current_run: proc "system" (this: ^Dw_Color_Glyph_Run_Enumerator, run: ^^Dw_Color_Glyph_Run) -> win.HRESULT,
}
