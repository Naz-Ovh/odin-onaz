// Adapted from opaste (clipboard-manager/src/text/ffi_linux.odin); see README.md.
package text

import "core:c"
import "core:dynlib"

// Fontconfig contains the dynamically resolved font lookup functions.
Fontconfig :: struct {
	__handle:                 dynlib.Library,
	FcInitLoadConfigAndFonts: proc "c" () -> rawptr,
	FcNameParse:              proc "c" (_: cstring) -> rawptr,
	FcConfigSubstitute:       proc "c" (_: rawptr, _: rawptr, _: c.int) -> c.int,
	FcDefaultSubstitute:      proc "c" (_: rawptr),
	FcFontSort:               proc "c" (
		_: rawptr,
		_: rawptr,
		_: c.int,
		_: ^rawptr,
		_: ^c.int,
	) -> ^Fc_Font_Set,
	FcFontMatch:              proc "c" (_: rawptr, _: rawptr, _: ^c.int) -> rawptr,
	FcPatternGetString:       proc "c" (_: rawptr, _: cstring, _: c.int, _: ^cstring) -> c.int,
	FcPatternGetInteger:      proc "c" (_: rawptr, _: cstring, _: c.int, _: ^c.int) -> c.int,
	FcPatternGetCharSet:      proc "c" (_: rawptr, _: cstring, _: c.int, _: ^rawptr) -> c.int,
	FcCharSetHasChar:         proc "c" (_: rawptr, _: u32) -> c.int,
	FcFontSetDestroy:         proc "c" (_: ^Fc_Font_Set),
	FcPatternDestroy:         proc "c" (_: rawptr),
	FcConfigDestroy:          proc "c" (_: rawptr),
	FcFini:                   proc "c" (),
}
// FreeType contains dynamically resolved rasterizer functions.
FreeType :: struct {
	__handle:           dynlib.Library,
	FT_Init_FreeType:   proc "c" (_: ^rawptr) -> c.int,
	FT_Done_FreeType:   proc "c" (_: rawptr) -> c.int,
	FT_New_Face:        proc "c" (_: rawptr, _: cstring, _: c.long, _: ^^FT_Face) -> c.int,
	FT_Done_Face:       proc "c" (_: ^FT_Face) -> c.int,
	FT_Select_Size:     proc "c" (_: ^FT_Face, _: c.int) -> c.int,
	FT_Set_Pixel_Sizes: proc "c" (_: ^FT_Face, _: u32, _: u32) -> c.int,
	FT_Load_Glyph:      proc "c" (_: ^FT_Face, _: u32, _: i32) -> c.int,
	FT_Render_Glyph:    proc "c" (_: ^FT_Glyph_Slot, _: c.int) -> c.int,
	FT_New_Memory_Face: proc "c" (_: rawptr, _: [^]u8, _: c.long, _: c.long, _: ^^FT_Face) -> c.int,
	FT_Get_Char_Index:  proc "c" (_: ^FT_Face, _: u32) -> u32,
	FT_Get_Multi_Master: proc "c" (_: ^FT_Face, _: ^^FT_Multi_Master) -> c.int,
	FT_Set_Var_Design_Coordinates: proc "c" (
		_: ^FT_Face,
		_: u32,
		_: [^]c.long,
	) -> c.int,
}
// HarfBuzz contains dynamically resolved shaping functions.
HarfBuzz :: struct {
	__handle:                           dynlib.Library,
	hb_buffer_create:                   proc "c" () -> rawptr,
	hb_buffer_destroy:                  proc "c" (_: rawptr),
	hb_buffer_clear_contents:           proc "c" (_: rawptr),
	hb_buffer_add_utf8:                 proc "c" (
		_: rawptr,
		_: rawptr,
		_: c.int,
		_: u32,
		_: c.int,
	),
	hb_buffer_guess_segment_properties: proc "c" (_: rawptr),
	hb_buffer_set_script:                proc "c" (_: rawptr, _: u32),
	hb_buffer_set_direction:             proc "c" (_: rawptr, _: u32),
	hb_buffer_get_glyph_infos:          proc "c" (_: rawptr, _: ^u32) -> [^]HB_Glyph_Info,
	hb_buffer_get_glyph_positions:      proc "c" (_: rawptr, _: ^u32) -> [^]HB_Glyph_Position,
	hb_shape:                           proc "c" (_: rawptr, _: rawptr, _: rawptr, _: u32),
	hb_ft_font_create_referenced:       proc "c" (_: ^FT_Face) -> rawptr,
	hb_ft_font_changed:                 proc "c" (_: rawptr),
	hb_font_destroy:                    proc "c" (_: rawptr),
	// Optional (HarfBuzz 2.6): nil falls back to measuring "H".
	hb_ot_metrics_get_position:         proc "c" (_: rawptr, _: u32, _: ^i32) -> c.int,
}
// Fc_Font_Set is the public fontconfig font set layout.
Fc_Font_Set :: struct {
	nfont, sfont: c.int,
	fonts:        [^]rawptr,
}
// FT_Generic is FreeType's generic client data.
FT_Generic :: struct {
	data, finalizer: rawptr,
}
// FT_BBox is a FreeType outline bounding box.
FT_BBox :: struct {
	x_min, y_min, x_max, y_max: c.long,
}
// FT_Vector is a FreeType two-dimensional vector.
FT_Vector :: struct {
	x, y: c.long,
}
// FT_Bitmap_Size describes a fixed-size strike.
FT_Bitmap_Size :: struct {
	height, width:        i16,
	size, x_ppem, y_ppem: c.long,
}
// FT_Bitmap describes rasterized pixels.
FT_Bitmap :: struct {
	rows, width:              u32,
	pitch:                    c.int,
	buffer:                   [^]u8,
	num_grays:                u16,
	pixel_mode, palette_mode: u8,
	palette:                  rawptr,
}
// FT_Glyph_Metrics contains glyph dimensions in 26.6 units.
FT_Glyph_Metrics :: struct {
	width,
	height,
	hori_bearing_x,
	hori_bearing_y,
	hori_advance,
	vert_bearing_x,
	vert_bearing_y,
	vert_advance: c.long,
}
// FT_Glyph_Slot is the public glyph slot prefix through bitmap_top.
FT_Glyph_Slot :: struct {
	library, face, next:                      rawptr,
	glyph_index:                              u32,
	generic:                                  FT_Generic,
	metrics:                                  FT_Glyph_Metrics,
	linear_hori_advance, linear_vert_advance: c.long,
	advance:                                  FT_Vector,
	format:                                   u32,
	bitmap:                                   FT_Bitmap,
	bitmap_left, bitmap_top:                  c.int,
}
// FT_Face is the public face prefix through size.
FT_Face :: struct {
	num_faces, face_index, face_flags, style_flags, num_glyphs:         c.long,
	family_name, style_name:                                            cstring,
	num_fixed_sizes:                                                    c.int,
	available_sizes:                                                    [^]FT_Bitmap_Size,
	num_charmaps:                                                       c.int,
	charmaps:                                                           rawptr,
	generic:                                                            FT_Generic,
	bbox:                                                               FT_BBox,
	units_per_em:                                                       u16,
	ascender, descender, height, max_advance_width, max_advance_height: i16,
	underline_position, underline_thickness:                            i16,
	glyph:                                                              ^FT_Glyph_Slot,
	size:                                                               ^FT_Size,
}
// FT_Size_Metrics describes scaled face metrics.
FT_Size_Metrics :: struct {
	x_ppem, y_ppem:                                             u16,
	x_scale, y_scale, ascender, descender, height, max_advance: c.long,
}
// FT_Size is the public size prefix through metrics.
FT_Size :: struct {
	face:    rawptr,
	generic: FT_Generic,
	metrics: FT_Size_Metrics,
}
// FT_MM_Axis is one variable-font axis (FreeType FT_MM_Axis).
FT_MM_Axis :: struct {
	name:                 cstring,
	tag:                  u32,
	minimum, maximum, def: c.long,
}
// FT_Multi_Master is a face's variable-font table (FreeType
// FT_Multi_Master, obtained through FT_Get_Multi_Master and freed
// by calling it again with a nil out pointer; FT_Get_MMVar and
// FT_Done_MMVar are macros over this in the C headers).
FT_Multi_Master :: struct {
	num_axes, num_designs: u32,
	axis:                  [^]FT_MM_Axis,
	instance:              rawptr,
}
// HB_Glyph_Info describes one shaped glyph.
HB_Glyph_Info :: struct {
	codepoint, mask, cluster, reserved1, reserved2: u32,
}
// HB_Glyph_Position describes a shaped glyph's position.
HB_Glyph_Position :: struct {
	x_advance, y_advance, x_offset, y_offset: i32,
	reserved:                                 u32,
}

FT_FACE_FLAG_SCALABLE :: 1
FT_FACE_FLAG_COLOR :: 1 << 14
FT_LOAD_TARGET_LIGHT :: 1 << 16
FT_LOAD_COLOR :: 1 << 20
FT_RENDER_MODE_NORMAL :: 0
FT_RENDER_MODE_LIGHT :: 1
FT_PIXEL_MODE_GRAY :: 2
FT_PIXEL_MODE_BGRA :: 7
// HB_OT_METRICS_TAG_CAP_HEIGHT is the tag 'cpht' (OS/2 sCapHeight).
HB_OT_METRICS_TAG_CAP_HEIGHT :: u32('c') << 24 | u32('p') << 16 | u32('h') << 8 | u32('t')
