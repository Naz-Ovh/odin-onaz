#+build linux
// Right-to-left and colour glyph tests of the one-line path, on system fonts.
package text

import "core:strings"
import "core:testing"
import "onaz:gfx/canvas"

@(private = "file")
load_13px :: proc(t: ^testing.T, e: ^Engine) -> bool {
	if load(e) != nil {
		return false
	}
	return testing.expect(t, set_pixel_size(e, 26) == nil)
}

// clusters_of returns the byte offsets of the shaped glyphs, left to right.
@(private = "file")
clusters_of :: proc(t: ^testing.T, e: ^Engine, str: string, out: []int) -> []int {
	glyphs, err := shape(e, str, context.allocator)
	defer delete(glyphs)
	testing.expect(t, err == nil)
	n := min(len(glyphs), len(out))
	for g, i in glyphs[:n] {
		out[i] = int(g.cluster)
	}
	return out[:n]
}

@(test)
test_one_line_right_to_left_is_in_visual_order :: proc(t: ^testing.T) {
	e: Engine
	defer unload(&e)
	if !load_13px(t, &e) {
		return
	}
	buf: [64]int
	// Two Arabic words: offsets only fall from left to right.
	visual := clusters_of(t, &e, "حفظ الملف", buf[:])
	for i in 1 ..< len(visual) {
		testing.expectf(t, visual[i] <= visual[i - 1], "order %v", visual)
	}
	// An Arabic sentence with a Latin name: the last word is leftmost, the
	// first one rightmost, and the name keeps its own order.
	mixed := "اسمي John هنا"
	visual = clusters_of(t, &e, mixed, buf[:])
	last := strings.index(mixed, "هنا")
	name := strings.index(mixed, "John")
	testing.expectf(t, len(visual) > 0 && visual[0] >= last && visual[len(visual) - 1] == 0, "order %v", visual)
	at := -1
	for c, i in visual {
		if c == name {
			at = i
		}
	}
	testing.expectf(t, at >= 0 && at + 3 < len(visual) && visual[at + 1] == name + 1 && visual[at + 3] == name + 3, "name %v", visual)
	// In a left-to-right line the Arabic words still swap among themselves.
	line := "Open حفظ الملف now"
	visual = clusters_of(t, &e, line, buf[:])
	first_word, second_word := strings.index(line, "حفظ"), strings.index(line, "الملف")
	x_first, x_second := -1, -1
	for c, i in visual {
		if c == first_word {
			x_first = i
		}
		if c == second_word {
			x_second = i
		}
	}
	testing.expectf(t, visual[0] == 0 && x_second >= 0 && x_second < x_first, "order %v", visual)
}

// ink_height is how many rows of the columns [x0, x1) carry ink.
@(private = "file")
ink_height :: proc(c: ^canvas.Canvas, x0, x1: i32) -> (rows: i32) {
	for y in 0 ..< c.height {
		for x in x0 ..< x1 {
			if c.pixels[y * c.stride + x] != 0 {
				rows += 1
				break
			}
		}
	}
	return
}

@(test)
test_ellipsis_ends_the_line_on_its_reading_side :: proc(t: ^testing.T) {
	e: Engine
	defer unload(&e)
	if !load_13px(t, &e) {
		return
	}
	pixels: [160 * 48]u32
	c := canvas.Canvas{pixels = pixels[:], width = 160, height = 48, stride = 160, clip = {0, 0, 160, 48}}
	dots, werr := measure(&e, "…")
	testing.expect(t, werr == nil && dots > 0)
	for str, i in ([2]string{"حفظ الملف الكبير جدا في المجلد", "Typography of the whole folder"}) {
		pixels = {}
		width, err := draw(&e, &c, 0, 32, str, canvas.Color(0xffffffff), 150)
		testing.expect(t, err == nil && width > dots && width <= 150)
		left, right := ink_height(&c, 0, dots - 2), ink_height(&c, width - dots + 2, width)
		if i == 0 {
			testing.expectf(t, left > 0 && left <= 6, "ellipsis on the left, %v rows of ink", left)
		} else {
			testing.expectf(t, right > 0 && right <= 6, "ellipsis on the right, %v rows of ink", right)
		}
	}
}

@(test)
test_colour_glyphs_follow_the_text_alpha :: proc(t: ^testing.T) {
	e: Engine
	defer unload(&e)
	if !load_13px(t, &e) {
		return
	}
	solid, faded: [48 * 48]u32
	for pixels, i in ([2][]u32{solid[:], faded[:]}) {
		c := canvas.Canvas{pixels = pixels, width = 48, height = 48, stride = 48, clip = {0, 0, 48, 48}}
		// 0x73 is the disabled opacity (45%) applied to opaque white.
		_, err := draw(&e, &c, 4, 36, "😀", canvas.Color(0xffffffff) if i == 0 else canvas.Color(0x73737373), 44)
		testing.expect(t, err == nil)
	}
	coloured, peak_solid, peak_faded: u32
	for p, i in solid {
		if (p >> 16) & 0xff != p & 0xff {
			coloured += 1
		}
		peak_solid = max(peak_solid, p >> 24)
		peak_faded = max(peak_faded, faded[i] >> 24)
	}
	if coloured == 0 {
		return // no colour emoji font on this machine
	}
	testing.expect_value(t, peak_solid, 255)
	testing.expect_value(t, peak_faded, 0x73)
}

@(test)
test_tall_marks_stay_inside_buttons_and_fields :: proc(t: ^testing.T) {
	e: Engine
	defer unload(&e)
	if load(&e) != nil {
		return
	}
	pixels: [256 * 128]u32
	for scale in ([?]i32{100, 125, 150, 200}) {
		testing.expect(t, set_pixel_size(&e, (13 * scale + 50) / 100) == nil)
		cap := cap_height(&e)
		for logical in ([?]i32{24, 28}) {
			h := (logical * scale + 50) / 100
			for str in ([?]string{"সংরক্ষণ করুন", "র্কিঁ কৃ", "बंद करें", "हिंदी र्कीं ङ्कृ", "حفظ الملف", "إعدادات ولاية"}) {
				pixels = {}
				// A margin of 24 rows on both sides shows ink that would be cut.
				c := canvas.Canvas{pixels = pixels[:], width = 256, height = h + 48, stride = 256, clip = {0, 0, 256, h + 48}}
				_, err := draw(&e, &c, 2, 24 + (h + cap + 1) / 2, str, canvas.Color(0xffffffff), 250)
				testing.expect(t, err == nil)
				for y in 0 ..< c.height {
					if y >= 24 && y < 24 + h {
						continue
					}
					for x in 0 ..< c.width {
						if pixels[y * 256 + x] >> 24 > CAP_INK {
							testing.expectf(t, false, "%q at %v%% leaves the %v px box at row %v", str, scale, h, y - 24)
							return
						}
					}
				}
			}
		}
	}
}
