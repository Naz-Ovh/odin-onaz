// Where one line of text sits in a control, and which way it reads.
package ui

import "core:unicode"

// text_baseline places one line of text in the box from y with height h:
// its capital letters are centred, on a whole pixel. A spare pixel goes
// above them, or below with spare_below (tabs). Without a cap_height
// callback the line box is centred instead.
text_baseline :: proc(text: Text_Iface, y, h: i32, style: Text_Style, spare_below := false) -> i32 {
	if text.cap_height != nil {
		if cap := text.cap_height(text.ctx, style); cap > 0 {
			return sat_add(y, (h + cap + (0 if spare_below else 1)) / 2)
		}
	}
	ascent, line_h: i32
	if text.metrics != nil {
		ascent, _, line_h = text.metrics(text.ctx, style)
	} else {
		size := style.size_px if style.size_px > 0 else 13
		ascent, line_h = size * 4 / 5, size * 6 / 5
	}
	return sat_add(y, sat_add(max(0, ascent), max(0, (h - max(0, line_h)) / 2)))
}

// text_is_rtl reports text that reads right to left: its first letter is
// Hebrew, Arabic or another right-to-left script.
text_is_rtl :: proc(s: string) -> bool {
	for r in s {
		if rune_is_rtl(r) {
			return true
		}
		if unicode.is_letter(r) {
			return false
		}
	}
	return false
}

// rune_is_rtl reports a letter or mark of a right-to-left script.
rune_is_rtl :: #force_inline proc "contextless" (r: rune) -> bool {
	switch r {
	case 0x0590 ..= 0x08ff, 0xfb1d ..= 0xfdff, 0xfe70 ..= 0xfeff, 0x10800 ..= 0x10fff, 0x1e800 ..= 0x1efff:
		return true
	}
	return false
}

// text_has_rtl reports any right-to-left letter, so byte order and
// screen order may differ.
text_has_rtl :: proc(s: string) -> bool {
	for r in s {
		if r >= 0x590 && rune_is_rtl(r) {
			return true
		}
	}
	return false
}
