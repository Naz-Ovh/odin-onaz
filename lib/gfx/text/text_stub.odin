#+build !linux
#+build !windows
#+build !darwin
package text

import "core:mem"
import "onaz:gfx/canvas"

// Text_Error and Error are declared in text_error.odin (portable).
// Glyph cache key (mirrors the Linux engine layout for callers).
Glyph_Key :: struct {
	font:   int,
	id:     u32,
	px:     i32,
	weight: i16,
}
// Glyph describes cached pixels (unused on this platform).
Glyph :: struct {
	left, top, w, h: i32,
	color:           bool,
	offset:          int,
}
// Shaped_Glyph records a glyph and its run position.
Shaped_Glyph :: struct {
	font:                        i32,
	id, cluster:                 u32,
	advance, x_offset, y_offset: i32,
}
// Engine is the unsupported-platform stub; the zero value is valid.
Engine :: struct {
	loaded:      bool,
	bold:        bool,
	px:          i32,
	allocator:   mem.Allocator,
	shape_cache: Shape_Cache,
	shape_fonts: int,
	pshaped:     [PARA_SHAPE_CACHE_MAX]Para_Shape_Cache_Entry,
	pshape_tick: u32,
}

// load always fails on this platform.
@(require_results)
load :: proc(e: ^Engine, allocator := context.allocator) -> Error {
	_ = allocator
	e^ = {}
	return Text_Error.Unsupported
}

// load_bold always fails on this platform.
@(require_results)
load_bold :: proc(e: ^Engine, allocator := context.allocator) -> Error {
	return load(e, allocator)
}

// unload resets the stub engine.
unload :: proc(e: ^Engine) {
	e^ = {}
}

// set_pixel_size always fails on this platform.
@(require_results)
set_pixel_size :: proc(e: ^Engine, px: i32) -> Error {
	_ = e
	_ = px
	return Text_Error.Unsupported
}

// metrics returns zeroes on this platform.
metrics :: proc(e: ^Engine) -> (ascent, descent, line_height: i32) {
	_ = e
	return
}

// cap_height returns zero on this platform.
cap_height :: proc(e: ^Engine) -> i32 {
	_ = e
	return 0
}

// measure always fails on this platform.
@(require_results)
measure :: proc(e: ^Engine, text: string) -> (width: i32, err: Error) {
	_ = e
	_ = text
	return 0, Text_Error.Unsupported
}

// register_font_file always fails on this platform.
@(require_results)
register_font_file :: proc(e: ^Engine, family, path: string, weight: i16 = 0, italic: bool = false, face_index: i32 = 0) -> (Font_Id, Error) {
	_ = e
	_ = family
	_ = path
	_ = weight
	_ = italic
	_ = face_index
	return 0, Text_Error.Unsupported
}

// register_font_memory always fails on this platform.
@(require_results)
register_font_memory :: proc(e: ^Engine, family: string, data: []u8, weight: i16 = 0, italic: bool = false, face_index: i32 = 0) -> (Font_Id, Error) {
	_ = e
	_ = family
	_ = data
	_ = weight
	_ = italic
	_ = face_index
	return 0, Text_Error.Unsupported
}

// draw_paragraph_styled always fails on this platform.
@(require_results)
draw_paragraph_styled :: proc(e: ^Engine, c: ^canvas.Canvas, text: string, layout: Paragraph_Layout, x, y: i32) -> Error {
	_ = e
	_ = c
	_ = text
	_ = layout
	_ = x
	_ = y
	return Text_Error.Unsupported
}

// shape_paragraph always fails on this platform: paragraph layout
// is available through the portable layout_into core only.
@(private, require_results)
shape_paragraph :: proc(
	e: ^Engine,
	text: string,
	allocator := context.temp_allocator,
) -> (clusters: []Cluster, advances: []i32, metrics: Paragraph_Metrics, err: Error) {
	_ = e
	_ = text
	_ = allocator
	return nil, nil, {}, Text_Error.Unsupported
}

// shape_paragraph_styled always fails on this platform: styled
// layout is available through the portable layout_into_styled
// core only.
@(private, require_results)
shape_paragraph_styled :: proc(
	e: ^Engine,
	text: string,
	spans: []Styled_Span,
	allocator := context.temp_allocator,
) -> (clusters: []Cluster, advances: []i32, metrics: Paragraph_Metrics, styles: []Text_Style, cluster_metrics: []Paragraph_Metrics, err: Error) {
	_ = e
	_ = text
	_ = spans
	_ = allocator
	return nil, nil, {}, nil, nil, Text_Error.Unsupported
}

// draw always fails on this platform.
@(require_results)
draw :: proc(e: ^Engine, c: ^canvas.Canvas, x, baseline: i32, text: string, color: canvas.Color, max_width: i32) -> (width: i32, err: Error) {
	_ = e
	_ = c
	_ = x
	_ = baseline
	_ = text
	_ = color
	_ = max_width
	return 0, Text_Error.Unsupported
}
