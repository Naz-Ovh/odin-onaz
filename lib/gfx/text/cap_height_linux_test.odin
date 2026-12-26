#+build linux
package text

import "core:os"
import "core:testing"
import "onaz:gfx/canvas"

// CAP_FONTS are tried as the default font; a missing file is skipped.
@(private = "file")
CAP_FONTS := [?]cstring{
	"/usr/share/fonts/Required-Fonts/NotoSans-Regular.ttf",
	"/usr/share/fonts/Required-Fonts/GoogleSansFlex_9pt-Regular.ttf",
	"/usr/share/fonts/Required-Fonts/HindSiliguri-Regular.ttf",
	"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
}

// cap_engine loads an engine whose default font is the file at path. The
// matched font's character set stays, which covers the Latin drawn here.
@(private = "file")
cap_engine :: proc(t: ^testing.T, e: ^Engine, path: cstring) -> bool {
	if !os.exists(string(path)) || load(e) != nil {
		return false
	}
	e.fonts[0].file, e.fonts[0].index = path, 0
	return testing.expect(t, open_font(e, 0))
}

// ink_rows draws str with its baseline in a box of height h and returns
// the free rows above and below the ink.
@(private = "file")
ink_rows :: proc(t: ^testing.T, e: ^Engine, str: string, h, baseline: i32) -> (above, below: i32) {
	pixels: [128 * 128]u32
	c := canvas.Canvas{pixels = pixels[:], width = 128, height = h, stride = 128, clip = {0, 0, 128, h}}
	_, err := draw(e, &c, 2, baseline, str, canvas.Color(0xffffffff), 124)
	testing.expect(t, err == nil)
	top, bottom: i32 = h, -1
	for y in 0 ..< h {
		for x in 0 ..< i32(128) {
			// Faint antialias fringes do not count as letter.
			if pixels[y * 128 + x] >> 24 > CAP_INK {
				top, bottom = min(top, y), max(bottom, y)
			}
		}
	}
	return top, h - 1 - bottom
}

@(test)
test_cap_height_centres_capitals_and_leaves_tail_room :: proc(t: ^testing.T) {
	for path in CAP_FONTS {
		e: Engine
		if !cap_engine(t, &e, path) {
			unload(&e)
			continue
		}
		defer unload(&e)
		for scale in ([?]i32{100, 125, 150, 200}) {
			testing.expect(t, set_pixel_size(&e, (13 * scale + 50) / 100) == nil)
			cap := cap_height(&e)
			ascent, _, _ := metrics(&e)
			testing.expect(t, cap > 0 && cap <= ascent)
			// Button, field and the text part of an underlined tab.
			for logical, i in ([?]i32{24, 28, 28}) {
				h := (logical * scale + 50) / 100
				spare_above := i32(0) if i == 2 else 1
				base := (h + cap + spare_above) / 2
				above, below := ink_rows(t, &e, "H", h, base)
				_, tail := ink_rows(t, &e, "pgy", h, base)
				testing.expectf(t, abs(above - below) <= 1, "%v %v%% h=%v: %v above, %v below", path, scale, h, above, below)
				testing.expectf(t, tail >= (4 * scale + 50) / 100, "%v %v%% h=%v: %v free under tails", path, scale, h, tail)
			}
		}
	}
}
