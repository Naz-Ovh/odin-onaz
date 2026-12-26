// Faded bitmap compositing: colour glyphs follow the text colour's alpha.
package canvas

// FADE_CHUNK is how many pixels blend_bitmap_faded scales at a time.
@(private)
FADE_CHUNK :: 128

// blend_bitmap_faded is blend_bitmap with every source pixel scaled by
// opacity/255 first. Rows are scaled in stack chunks; nothing is allocated.
blend_bitmap_faded :: proc(c: ^Canvas, x, y: i32, src: []u32, w, h, stride: i32, opacity: u8) {
	assert(w >= 0 && h >= 0 && stride >= w && i64(len(src)) >= i64(stride) * i64(h))
	buf: [FADE_CHUNK]u32 = ---
	k := u32(opacity)
	for row in 0 ..< h {
		for left: i32 = 0; left < w; left += FADE_CHUNK {
			n := min(FADE_CHUNK, w - left)
			part := src[int(row) * int(stride) + int(left):][:int(n)]
			for p, i in part {
				// Premultiplied channels, two per 16-bit lane, rounded like blending.
				rb := (p & 0x00ff00ff) * k + 0x00800080
				ag := ((p >> 8) & 0x00ff00ff) * k + 0x00800080
				rb = ((rb + ((rb >> 8) & 0x00ff00ff)) >> 8) & 0x00ff00ff
				ag = (ag + ((ag >> 8) & 0x00ff00ff)) & 0xff00ff00
				buf[i] = rb | ag
			}
			blend_bitmap(c, x + left, y + row, buf[:n], n, 1, n)
		}
	}
}
