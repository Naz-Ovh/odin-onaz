#+build linux
// Adapted from opaste (clipboard-manager/src/text/text_linux_test.odin); see README.md.
#+private
package text

import "onaz:gfx/canvas"
import "core:testing"

// test_engine verifies metrics, shaping, fallback, color, and truncation.
@(test)
test_engine :: proc(t: ^testing.T) {
	e: Engine
	err := load(&e)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer unload(&e)
	err = set_pixel_size(&e, 16)
	testing.expect_value(t, err, nil)
	a, d, h := metrics(&e)
	testing.expect(t, a > 0 && d > 0 && h >= 16 && h <= 28)
	w, measure_err := measure(&e, "Hello")
	testing.expect(t, measure_err == nil && w > 0)
	w, measure_err = measure(&e, "")
	testing.expect(t, measure_err == nil && w == 0)
	w, measure_err = measure(&e, "বাংলা")
	testing.expect(t, measure_err == nil && w > 0)
	font := choose_font(&e, 'ব', 0, -1)
	if e.fc.FcCharSetHasChar(e.fonts[0].charset, u32('ব')) == 0 {
		testing.expect(t, font != 0)
	}
	testing.expect_value(t, choose_font(&e, 'া', 0, font), font)
	pixels: [64 * 64]u32
	cv := canvas.canvas_make(pixels[:], 64, 64, 64)
	canvas.clear(&cv, canvas.Color(0xffffffff))
	_, err = draw(&e, &cv, 0, 32, "😀", canvas.Color(0xff000000), 64)
	testing.expect_value(t, err, nil)
	colored := false
	for p in pixels {
		if p != 0xffffffff &&
		   (((p >> 16) & 255) != ((p >> 8) & 255) || ((p >> 8) & 255) != (p & 255)) {
			colored = true
		}
	}
	testing.expect(t, colored)
	canvas.clear(&cv, canvas.Color(0xffffffff))
	w, err = draw(
		&e,
		&cv,
		0,
		32,
		"A long line that must be truncated",
		canvas.Color(0xff000000),
		60,
	)
	testing.expect(t, err == nil && w <= 60)
	ink := false
	for p in pixels {
		if p != 0xffffffff {
			ink = true
		}
	}
	testing.expect(t, ink)
}
// test_glyph_cache_sizes verifies cached glyphs survive size changes.
@(test)
test_glyph_cache_sizes :: proc(t: ^testing.T) {
	e: Engine
	err := load(&e)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer unload(&e)
	pixels: [64 * 64]u32
	cv := canvas.canvas_make(pixels[:], 64, 64, 64)
	err = set_pixel_size(&e, 14)
	testing.expect_value(t, err, nil)
	_, err = draw(&e, &cv, 0, 32, "A", canvas.Color(0xff000000), 64)
	testing.expect_value(t, err, nil)
	glyphs, shape_err := shape(&e, "A", context.allocator)
	defer delete(glyphs)
	testing.expect(t, shape_err == nil && len(glyphs) == 1)
	if shape_err != nil || len(glyphs) != 1 {
		return
	}
	key := Glyph_Key{int(glyphs[0].font), glyphs[0].id, 14, 400}
	small, found := e.cache[key]
	testing.expect(t, found)
	err = set_pixel_size(&e, 20)
	testing.expect_value(t, err, nil)
	_, err = draw(&e, &cv, 0, 32, "A", canvas.Color(0xff000000), 64)
	testing.expect_value(t, err, nil)
	key.px = 20
	large, large_found := e.cache[key]
	testing.expect(t, large_found && small.w < large.w)
	cache_len := len(e.cache)
	err = set_pixel_size(&e, 14)
	testing.expect_value(t, err, nil)
	_, err = draw(&e, &cv, 0, 32, "A", canvas.Color(0xff000000), 64)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(e.cache), cache_len)
}

// test_zero verifies unloaded engines are safe.
@(test)
test_zero :: proc(t: ^testing.T) {
	e: Engine
	unload(&e)
	unload(&e)
	_, err := measure(&e, "hello")
	testing.expect(t, err != nil)
}

// test_color_strike verifies the bitmap path using a matching fontconfig entry.
@(test)
test_color_strike :: proc(t: ^testing.T) {
	e: Engine
	err := load(&e)
	if err != nil {
		testing.expect_value(t, err, nil)
		return
	}
	defer unload(&e)
	err = set_pixel_size(&e, 16)
	testing.expect_value(t, err, nil)
	found := false
	for &font, i in e.fonts {
		if e.fc.FcCharSetHasChar(font.charset, 0x1f600) != 0 && open_font(&e, i) && font.color {
			e.fonts[0], e.fonts[i] = e.fonts[i], e.fonts[0]
			found = true
			break
		}
	}
	testing.expect(t, found)
	if !found {
		return
	}
	pixels: [64 * 64]u32
	cv := canvas.canvas_make(pixels[:], 64, 64, 64)
	canvas.clear(&cv, canvas.Color(0xffffffff))
	_, err = draw(&e, &cv, 0, 32, "😀", canvas.Color(0xff000000), 64)
	testing.expect_value(t, err, nil)
	colored := false
	for p in pixels {
		if p != 0xffffffff &&
		   (((p >> 16) & 255) != ((p >> 8) & 255) || ((p >> 8) & 255) != (p & 255)) {
			colored = true
		}
	}
	testing.expect(t, colored)
}

// test_face_limit verifies open faces are capped while matches remain available.
@(test)
test_face_limit :: proc(t: ^testing.T) {
	e: Engine
	err := load(&e)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer unload(&e)
	for i in 0 ..< len(e.fonts) {
		if e.open_faces == MAX_OPEN_FACES {
			break
		}
		_ = open_font(&e, i)
	}
	testing.expect_value(t, e.open_faces, MAX_OPEN_FACES)
	remaining := false
	for &font, i in e.fonts {
		if !font.opened && !font.failed {
			remaining = true
			testing.expect(t, !open_font(&e, i))
			testing.expect(t, !font.failed)
			break
		}
	}
	testing.expect(t, remaining)
	testing.expect_value(t, choose_font(&e, 'A', 0, -1), 0)
	testing.expect_value(t, e.open_faces, MAX_OPEN_FACES)
}

// test_emoji_presentation checks text, variation selectors, keycaps, and ZWJ runs.
@(test)
test_emoji_presentation :: proc(t: ^testing.T) {
	e: Engine
	err := load(&e)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer unload(&e)
	testing.expect_value(t, choose_font(&e, 'A', 0, -1), 0)
	emoji := -1
	for font, i in e.fonts {
		if font.emoji {
			testing.expect_value(t, emoji, -1)
			emoji = i
		}
	}
	testing.expect(t, emoji >= 0)
	if emoji < 0 {
		return
	}
	plain := choose_font(&e, '❤', 0, -1)
	first := -1
	for font, i in e.fonts {
		if e.fc.FcCharSetHasChar(font.charset, u32('❤')) != 0 {
			first = i
			break
		}
	}
	testing.expect_value(t, plain, first)
	testing.expect_value(t, choose_font(&e, '❤', 0xfe0f, -1), emoji)
	for line in ([3]string{"❤️", "1️⃣", "👩‍💻"}) {
		glyphs, shape_err := shape(&e, line)
		testing.expect(t, shape_err == nil && len(glyphs) > 0)
		for glyph in glyphs {
			testing.expect_value(t, glyph.font, i32(emoji))
		}
		delete(glyphs)
	}
}
