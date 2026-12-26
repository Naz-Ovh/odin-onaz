// Adapted from opaste (clipboard-manager/src/text/fonts_linux.odin); see README.md.
package text

import "core:c"
import "core:dynlib"
import "core:mem"
import "core:sync"
import "core:unicode"

// Text_Error and Error are declared in text_error.odin (portable).
MAX_OPEN_FACES :: 16
// Font_Kind says where a Font slot came from. The zero value is
// the fontconfig fallback the engine loaded at startup.
Font_Kind :: enum u8 {
	Fontconfig_File,
	Registered_File,
	Registered_Memory,
}
// Font holds a fontconfig match and its lazily opened face, or a
// caller-registered file/memory face. Registered faces are opened
// at registration and stay open until unload. For memory fonts
// the data slice is caller-owned: the engine stores it as-is and
// never copies or frees it (see register_font_memory).
Font :: struct {
	file:           cstring,
	index:          i32,
	charset:        rawptr,
	face:           ^FT_Face,
	hb:             rawptr,
	color:          bool,
	emoji:          bool,
	strike_px:      i32,
	opened, failed: bool,
	kind:           Font_Kind,
	family:         string, // registered family name (owned copy)
	weight:         i16, // CSS-scale home weight (0 = 400)
	italic:         bool,
	data:           []u8, // caller-owned memory source (not freed)
	file_copy:      []u8, // owned copy of a registered file path
	keep_pattern:   rawptr, // queried fontconfig pattern owning charset
	mmvar:          rawptr, // FT_MM_Var when the face is variable
	var_defaults:   []c.long, // design-coordinate defaults per axis
	wght_axis:      int,
	wght_min:       i32, // wght axis range in CSS weight units
	wght_max:       i32,
	has_wght:       bool,
	cur_px:         i32, // pixel size currently set on the face
	cur_wght:       i32, // wght coordinate currently set (0 = unset)
}
// Engine owns the libraries, font matches, and popup-lifetime text state.
Engine :: struct {
	fc:              Fontconfig,
	ft:              FreeType,
	hb:              HarfBuzz,
	config, pattern: rawptr,
	emoji_match:     rawptr,
	font_set:        ^Fc_Font_Set,
	library, buffer: rawptr,
	fonts:           [dynamic]Font,
	allocator:       mem.Allocator,
	px:              i32,
	open_faces:      int,
	loaded:          bool,
	fc_user:         bool,
	bold:            bool,
	cache:           map[Glyph_Key]Glyph,
	gray:            [dynamic]u8,
	color_pixels:    [dynamic]u32,
	shape_cache:     Shape_Cache,
	shape_fonts:     int,
	shape_line:      [dynamic]u8,
	shape_out:       [SHAPE_SCRATCH_SLOTS][dynamic]Shaped_Glyph,
	shape_out_busy:  [SHAPE_SCRATCH_SLOTS]bool,
	pshaped:         [PARA_SHAPE_CACHE_MAX]Para_Shape_Cache_Entry,
	pshape_tick:     u32,
	caps: [CAP_SLOTS]Cap_Slot, // capital heights of the default font by size
}
// Fontconfig state is process-wide, so only the last engine to unload may finalize it.
@(private = "file")
fc_users: struct {
	lock:  sync.Mutex,
	count: int,
}

// fc_acquire records the engine as a fontconfig user before its first fontconfig call.
@(private = "file")
fc_acquire :: proc(e: ^Engine) {
	if sync.mutex_guard(&fc_users.lock) {
		fc_users.count += 1
		e.fc_user = true
	}
}

// fc_release ends the engine's fontconfig use and finalizes fontconfig after the last user.
@(private = "file")
fc_release :: proc(e: ^Engine) {
	if !e.fc_user {
		return
	}
	if sync.mutex_guard(&fc_users.lock) {
		fc_users.count -= 1
		if fc_users.count == 0 {
			e.fc.FcFini()
		}
		e.fc_user = false
	}
}

// load opens the font libraries and collects fallback matches.
@(require_results)
load :: proc(e: ^Engine, allocator := context.allocator) -> Error {
	if e.loaded {
		return nil
	}
	e.allocator = allocator
	e.shape_line = make([dynamic]u8, allocator)
	for i in 0..<SHAPE_SCRATCH_SLOTS {
		e.shape_out[i] = make([dynamic]Shaped_Glyph, allocator)
	}
	ok := false
	defer if !ok {
		unload(e)
	}
	n, _ := dynlib.initialize_symbols(&e.fc, "libfontconfig.so.1")
	if n < 0 {
		return Text_Error.Library_Missing
	}
	if n != 14 ||
	   e.fc.FcInitLoadConfigAndFonts == nil ||
	   e.fc.FcNameParse == nil ||
	   e.fc.FcConfigSubstitute == nil ||
	   e.fc.FcDefaultSubstitute == nil ||
	   e.fc.FcFontSort == nil ||
	   e.fc.FcFontMatch == nil ||
	   e.fc.FcPatternGetString == nil ||
	   e.fc.FcPatternGetInteger == nil ||
	   e.fc.FcPatternGetCharSet == nil ||
	   e.fc.FcCharSetHasChar == nil ||
	   e.fc.FcFontSetDestroy == nil ||
	   e.fc.FcPatternDestroy == nil ||
	   e.fc.FcConfigDestroy == nil ||
	   e.fc.FcFini == nil {
		return Text_Error.Symbol_Missing
	}
	n, _ = dynlib.initialize_symbols(&e.ft, "libfreetype.so.6")
	if n < 0 {
		return Text_Error.Library_Missing
	}
	if n != 12 ||
	   e.ft.FT_Init_FreeType == nil ||
	   e.ft.FT_Done_FreeType == nil ||
	   e.ft.FT_New_Face == nil ||
	   e.ft.FT_Done_Face == nil ||
	   e.ft.FT_Select_Size == nil ||
	   e.ft.FT_Set_Pixel_Sizes == nil ||
	   e.ft.FT_Load_Glyph == nil ||
	   e.ft.FT_Render_Glyph == nil ||
	   e.ft.FT_New_Memory_Face == nil ||
	   e.ft.FT_Get_Char_Index == nil ||
	   e.ft.FT_Get_Multi_Master == nil ||
	   e.ft.FT_Set_Var_Design_Coordinates == nil {
		return Text_Error.Symbol_Missing
	}
	n, _ = dynlib.initialize_symbols(&e.hb, "libharfbuzz.so.0")
	if n < 0 {
		return Text_Error.Library_Missing
	}
	if n < 13 ||
	   e.hb.hb_buffer_create == nil ||
	   e.hb.hb_buffer_destroy == nil ||
	   e.hb.hb_buffer_clear_contents == nil ||
	   e.hb.hb_buffer_add_utf8 == nil ||
	   e.hb.hb_buffer_guess_segment_properties == nil ||
	   e.hb.hb_buffer_set_script == nil ||
	   e.hb.hb_buffer_set_direction == nil ||
	   e.hb.hb_buffer_get_glyph_infos == nil ||
	   e.hb.hb_buffer_get_glyph_positions == nil ||
	   e.hb.hb_shape == nil ||
	   e.hb.hb_ft_font_create_referenced == nil ||
	   e.hb.hb_ft_font_changed == nil ||
	   e.hb.hb_font_destroy == nil {
		return Text_Error.Symbol_Missing
	}
	fc_acquire(e)
	e.config = e.fc.FcInitLoadConfigAndFonts()
	if e.config == nil {
		return Text_Error.Fontconfig_Failed
	}
	e.pattern = e.fc.FcNameParse("sans-serif:weight=bold" if e.bold else "sans-serif")
	if e.pattern == nil || e.fc.FcConfigSubstitute(e.config, e.pattern, 0) == 0 {
		return Text_Error.Fontconfig_Failed
	}
	e.fc.FcDefaultSubstitute(e.pattern)
	result: c.int
	e.font_set = e.fc.FcFontSort(e.config, e.pattern, 1, nil, &result)
	if e.font_set == nil {
		return Text_Error.Fontconfig_Failed
	}
	e.fonts = make([dynamic]Font, 0, int(e.font_set.nfont), allocator) or_return
	for i in 0 ..< int(e.font_set.nfont) {
		pat := e.font_set.fonts[i]
		font: Font
		index: c.int
		if e.fc.FcPatternGetString(pat, "file", 0, &font.file) != 0 ||
		   e.fc.FcPatternGetInteger(pat, "index", 0, &index) != 0 ||
		   e.fc.FcPatternGetCharSet(pat, "charset", 0, &font.charset) != 0 ||
		   font.file == nil ||
		   font.charset == nil {
			continue
		}
		font.index = i32(index)
		append(&e.fonts, font) or_return
	}
	if len(e.fonts) == 0 {
		return Text_Error.No_Fonts
	}
	err := load_emoji_match(e)
	if err != nil {
		return err
	}
	if e.ft.FT_Init_FreeType(&e.library) != 0 {
		return Text_Error.Face_Failed
	}
	e.buffer = e.hb.hb_buffer_create()
	if e.buffer == nil {
		return Text_Error.Shape_Failed
	}
	e.cache = make(map[Glyph_Key]Glyph, allocator = allocator)
	e.gray = make([dynamic]u8, allocator)
	e.color_pixels = make([dynamic]u32, allocator)
	e.px = 16
	e.loaded = true
	ok = true
	return nil
}
// load_bold loads like load but prefers a bold weight through fontconfig.
@(require_results)
load_bold :: proc(e: ^Engine, allocator := context.allocator) -> Error {
	e.bold = true
	return load(e, allocator)
}

// load_emoji_match retains the configured emoji family match when available.
@(private, require_results)
load_emoji_match :: proc(e: ^Engine) -> Error {
	pattern := e.fc.FcNameParse("emoji")
	if pattern == nil {
		return nil
	}
	defer e.fc.FcPatternDestroy(pattern)
	if e.fc.FcConfigSubstitute(e.config, pattern, 0) == 0 {
		return nil
	}
	e.fc.FcDefaultSubstitute(pattern)
	result: c.int
	e.emoji_match = e.fc.FcFontMatch(e.config, pattern, &result)
	if e.emoji_match == nil {
		return nil
	}
	font: Font
	index: c.int
	if e.fc.FcPatternGetString(e.emoji_match, "file", 0, &font.file) != 0 ||
	   e.fc.FcPatternGetInteger(e.emoji_match, "index", 0, &index) != 0 ||
	   e.fc.FcPatternGetCharSet(e.emoji_match, "charset", 0, &font.charset) != 0 ||
	   font.file == nil ||
	   font.charset == nil {
		return nil
	}
	font.index = i32(index)
	font.emoji = true
	for &match in e.fonts {
		if match.index == font.index && string(match.file) == string(font.file) {
			match.emoji = true
			return nil
		}
	}
	append(&e.fonts, font) or_return
	return nil
}
// unload releases all engine resources and resets it.
unload :: proc(e: ^Engine) {
	for &font in e.fonts {
		if font.hb != nil {
			e.hb.hb_font_destroy(font.hb)
		}
		if font.mmvar != nil {
			done_mmvar(e, font.face)
		}
		if font.face != nil {
			_ = e.ft.FT_Done_Face(font.face)
		}
		if font.keep_pattern != nil && e.fc.FcPatternDestroy != nil {
			e.fc.FcPatternDestroy(font.keep_pattern)
		}
		if len(font.var_defaults) > 0 {
			delete(font.var_defaults, e.allocator)
		}
		if len(font.family) > 0 {
			delete(font.family, e.allocator)
		}
		if len(font.file_copy) > 0 {
			delete(font.file_copy, e.allocator)
		}
	}
	if e.library != nil {
		_ = e.ft.FT_Done_FreeType(e.library)
	}
	if e.buffer != nil {
		e.hb.hb_buffer_destroy(e.buffer)
	}
	if e.font_set != nil {
		e.fc.FcFontSetDestroy(e.font_set)
	}
	if e.pattern != nil {
		e.fc.FcPatternDestroy(e.pattern)
	}
	if e.emoji_match != nil {
		e.fc.FcPatternDestroy(e.emoji_match)
	}
	if e.config != nil {
		e.fc.FcConfigDestroy(e.config)
	}
	fc_release(e)
	shape_cache_clear(e)
	para_shape_cache_clear(e)
	delete(e.shape_line)
	for i in 0..<SHAPE_SCRATCH_SLOTS {
		delete(e.shape_out[i])
	}
	delete(e.cache)
	delete(e.gray)
	delete(e.color_pixels)
	delete(e.fonts)
	if e.hb.__handle != nil {
		_ = dynlib.unload_library(e.hb.__handle)
	}
	if e.ft.__handle != nil {
		_ = dynlib.unload_library(e.ft.__handle)
	}
	if e.fc.__handle != nil {
		_ = dynlib.unload_library(e.fc.__handle)
	}
	e^ = {}
}
// open_font lazily opens a matched font and configures its size.
@(private, require_results)
open_font :: proc(e: ^Engine, index: int) -> bool {
	font := &e.fonts[index]
	if font.opened {
		return true
	}
	if font.failed || e.open_faces >= MAX_OPEN_FACES {
		return false
	}
	ok := false
	defer if !ok {
		if font.face != nil {
			_ = e.ft.FT_Done_Face(font.face)
			font.face = nil
		}
		font.failed = true
	}
	if font.kind == .Registered_Memory {
		if len(font.data) == 0 || e.ft.FT_New_Memory_Face(e.library, raw_data(font.data), c.long(len(font.data)), c.long(font.index), &font.face) != 0 {
			return false
		}
	} else if e.ft.FT_New_Face(e.library, font.file, c.long(font.index), &font.face) != 0 {
		return false
	}
	face := font.face
	if face.num_fixed_sizes > 0 &&
	   (face.face_flags & FT_FACE_FLAG_SCALABLE == 0 ||
			   face.face_flags & FT_FACE_FLAG_COLOR != 0) {
		font.color = true
		font.strike_px = i32(face.available_sizes[0].y_ppem >> 6)
		if font.strike_px <= 0 || e.ft.FT_Select_Size(face, 0) != 0 {
			return false
		}
		font.cur_px = font.strike_px
	} else if e.ft.FT_Set_Pixel_Sizes(face, 0, u32(e.px)) != 0 {
		return false
	} else {
		font.cur_px = e.px
	}
	font.hb = e.hb.hb_ft_font_create_referenced(face)
	if font.hb == nil {
		return false
	}
	probe_var_font(e, index)
	font.opened = true
	e.open_faces += 1
	ok = true
	return true
}
// set_pixel_size changes the device pixel size of opened faces.
@(require_results)
set_pixel_size :: proc(e: ^Engine, px: i32) -> Error {
	if !e.loaded || px <= 0 {
		return Text_Error.Face_Failed
	}
	if px == e.px {
		return nil
	}
	e.px = px
	for &font, i in e.fonts {
		if font.opened && !font.color && !ensure_font_px(e, i, int(px)) {
			return Text_Error.Face_Failed
		}
	}
	return nil
}
// metrics returns the first font's ascent, positive descent, and line height.
metrics :: proc(e: ^Engine) -> (ascent, descent, line_height: i32) {
	if !e.loaded || !open_font(e, 0) || e.fonts[0].face.size == nil {
		return
	}
	m := e.fonts[0].face.size.metrics
	return i32((m.ascender + 63) >> 6), i32((-m.descender + 63) >> 6), i32((m.height + 63) >> 6)
}
// CAP_INK is the coverage from which a row of "H" reads as part of the
// letter rather than as an antialiasing fringe.
CAP_INK :: 80

// cap_height returns the first font's capital height in the unit and scale
// of metrics, kept per size: the rows of "H" as painted (hinting moves them
// up to two pixels from OS/2 sCapHeight), else sCapHeight.
cap_height :: proc(e: ^Engine) -> i32 {
	if !e.loaded || !open_font(e, 0) {
		return 0
	}
	slot_of := &e.caps[e.px & (CAP_SLOTS - 1)]
	if slot_of.px == e.px {
		return slot_of.height
	}
	font := &e.fonts[0]
	if !ensure_font_px(e, 0, int(e.px)) || !ensure_var_weight(e, 0, font_home_weight(font^)) {
		return 0
	}
	height := painted_cap_rows(e, font)
	v: i32
	if height <= 0 && e.hb.hb_ot_metrics_get_position != nil && e.hb.hb_ot_metrics_get_position(font.hb, HB_OT_METRICS_TAG_CAP_HEIGHT, &v) != 0 {
		height = (v + 32) >> 6
	}
	slot_of^ = {e.px, height}
	return height
}
// painted_cap_rows rasterizes "H" and returns the rows it covers above the
// baseline; 0 when the font cannot draw it.
@(private)
painted_cap_rows :: proc(e: ^Engine, font: ^Font) -> i32 {
	h := e.ft.FT_Get_Char_Index(font.face, 'H')
	if h == 0 || font.color || e.ft.FT_Load_Glyph(font.face, h, FT_LOAD_TARGET_LIGHT) != 0 ||
	   e.ft.FT_Render_Glyph(font.face.glyph, FT_RENDER_MODE_LIGHT) != 0 {
		return 0
	}
	slot := font.face.glyph
	bitmap := slot.bitmap
	if bitmap.pixel_mode != FT_PIXEL_MODE_GRAY || bitmap.buffer == nil || bitmap.pitch <= 0 {
		return 0
	}
	// bitmap holds rows * pitch bytes, the first width of each row used.
	for y in 0 ..< int(bitmap.rows) {
		for x in 0 ..< int(bitmap.width) {
			if bitmap.buffer[y * int(bitmap.pitch) + x] > CAP_INK {
				return i32(slot.bitmap_top) - i32(y)
			}
		}
	}
	return 0
}
// choose_font selects the first font covering a rune, retaining marks with their base.
@(private)
choose_font :: proc(e: ^Engine, r, next: rune, previous: int) -> int {
	if previous >= 0 &&
	   (unicode.is_nonspacing_mark(r) ||
			   unicode.is_spacing_mark(r) ||
			   unicode.is_enclosing_mark(r) ||
			   r == 0x200c ||
			   r == 0x200d ||
			   (r >= 0xfe00 && r <= 0xfe0f)) {
		return previous
	}
	if (r >= 0x1f000 && r <= 0x1faff) || next == 0xfe0f {
		for &font, i in e.fonts {
			if font.emoji &&
			   !font.failed &&
			   e.fc.FcCharSetHasChar(font.charset, u32(r)) != 0 &&
			   open_font(e, i) {
				return i
			}
		}
	}
	for &font, i in e.fonts {
		if !font.failed && e.fc.FcCharSetHasChar(font.charset, u32(r)) != 0 && open_font(e, i) {
			return i
		}
	}
	return 0
}
