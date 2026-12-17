// Constraint layout geometry, rectangles and the integer layout solver.
package widget

// Rect is an integer cell rectangle.
Rect :: struct {
	x, y, w, h: int,
}

// rect_empty reports whether a rectangle has no cells.
@(require_results)
rect_empty :: proc(r: Rect) -> bool {
	return r.w <= 0 || r.h <= 0
}

// rect_contains reports whether the cell (x, y) lies inside r.
@(require_results)
rect_contains :: proc(r: Rect, x, y: int) -> bool {
	if rect_empty(r) {
		return false
	}
	if x < r.x || y < r.y {
		return false
	}
	return i64(x)-i64(r.x) < i64(r.w) && i64(y)-i64(r.y) < i64(r.h)
}

// rect_inner shrinks a rectangle by margin on every side.
@(require_results)
rect_inner :: proc(r: Rect, margin: int) -> Rect {
	m := max(0, margin)
	w := max(0, r.w)
	h := max(0, r.h)
	lx := min(m, w)
	rx := min(m, w-lx)
	ty := min(m, h)
	by := min(m, h-ty)
	return Rect{x = r.x + lx, y = r.y + ty, w = w - lx - rx, h = h - ty - by}
}

// rect_shrink shrinks each side of a rectangle by its own amount.
@(require_results)
rect_shrink :: proc(r: Rect, left, top, right, bottom: int) -> Rect {
	w := max(0, r.w)
	h := max(0, r.h)
	l := min(max(0, left), w)
	rr := min(max(0, right), w-l)
	t := min(max(0, top), h)
	b := min(max(0, bottom), h-t)
	return Rect{x = r.x + l, y = r.y + t, w = w - l - rr, h = h - t - b}
}

// rect_intersect returns the overlapping cells of a and b, or an empty rect.
@(require_results)
rect_intersect :: proc(a, b: Rect) -> Rect {
	if rect_empty(a) || rect_empty(b) {
		return {}
	}
	ax0 := i64(a.x)
	ay0 := i64(a.y)
	ax1 := ax0 + i64(a.w)
	ay1 := ay0 + i64(a.h)
	bx0 := i64(b.x)
	by0 := i64(b.y)
	bx1 := bx0 + i64(b.w)
	by1 := by0 + i64(b.h)
	x0 := max(ax0, bx0)
	y0 := max(ay0, by0)
	x1 := min(ax1, bx1)
	y1 := min(ay1, by1)
	if x1 <= x0 || y1 <= y0 {
		return {}
	}
	return Rect{x = int(x0), y = int(y0), w = int(x1 - x0), h = int(y1 - y0)}
}

// Direction is the axis along which layout_split splits an area.
Direction :: enum u8 {
	Horizontal,
	Vertical,
}

// Length fixes a segment to an exact cell count.
Length :: distinct int
// Min enforces a minimum size and shares leftover space with Fill segments.
Min :: distinct int
// Max caps a segment at a cell count and prefers that size when space allows.
Max :: distinct int
// Percentage sizes a segment as a percentage of the usable area.
Percentage :: distinct int
// Ratio sizes a segment as num/den of the usable area.
Ratio :: struct {
	num, den: int,
}
// Fill distributes leftover space proportionally by weight.
Fill :: distinct int

// Constraint is one segment rule for layout_split.
Constraint :: union {
	Length,
	Min,
	Max,
	Percentage,
	Ratio,
	Fill,
}

@(private)
clamp_to_int :: proc(v: i64) -> int {
	if v > i64(max(int)) {
		return max(int)
	}
	if v < i64(min(int)) {
		return min(int)
	}
	return int(v)
}

@(private)
scaled_size :: proc(base, num, den, cap: i64) -> i64 {
	if base <= 0 || num <= 0 || den <= 0 {
		return 0
	}
	v := (i128(base) * i128(num)) / i128(den)
	if v <= 0 {
		return 0
	}
	if v >= i128(cap) {
		return cap
	}
	return i64(v)
}

@(private)
flex_weight :: proc(c: Constraint) -> i64 {
	switch v in c {
	case Min:
		return 1
	case Fill:
		w := i64(int(v))
		if w < 1 {
			return 1
		}
		return w
	case Length, Max, Percentage, Ratio:
		return 0
	}
	return 0
}

// layout_split splits area along dir using Ratatui-style constraints and writes
// the resulting rectangles into out, returning the number of written rects.
// It allocates nothing and fails without writing when out is too small or a
// Ratio has a non-positive denominator or negative numerator.
@(require_results)
layout_split :: proc(area: Rect, dir: Direction, constraints: []Constraint, out: []Rect, spacing := 0) -> (count: int, ok: bool) {
	n := len(constraints)
	if n == 0 {
		return 0, true
	}
	if len(out) < n {
		return 0, false
	}
	for c in constraints {
		if r, is_ratio := c.(Ratio); is_ratio {
			if r.den <= 0 || r.num < 0 {
				return 0, false
			}
		}
	}
	for i in 0 ..< n {
		out[i] = Rect{}
	}
	area_w := max(0, area.w)
	area_h := max(0, area.h)
	main_len: i64 = i64(area_w)
	if dir == .Vertical {
		main_len = i64(area_h)
	}
	if main_len <= 0 {
		for i in 0 ..< n {
			if dir == .Horizontal {
				out[i] = Rect{x = area.x, y = area.y, w = 0, h = area_h}
			} else {
				out[i] = Rect{x = area.x, y = area.y, w = area_w, h = 0}
			}
		}
		return n, true
	}
	sp := i64(max(0, spacing))
	sp_total: i64 = 0
	if sp > 0 && n > 1 {
		if sp > main_len/i64(n-1) {
			sp_total = main_len
		} else {
			sp_total = sp * i64(n-1)
		}
	}
	usable := main_len - sp_total
	if usable < 0 {
		usable = 0
	}

	// Reserve Min lower bounds first; they are the strongest rule.
	min_total: i64 = 0
	for c, i in constraints {
		if m, is_min := c.(Min); is_min {
			sz := i64(max(0, int(m)))
			if sz > usable {
				sz = usable
			}
			out[i].w = int(sz)
			min_total += sz
		}
	}
	if min_total > usable {
		excess := min_total - usable
		for i := n - 1; i >= 0 && excess > 0; i -= 1 {
			#partial switch _ in constraints[i] {
			case Min:
				cur := i64(out[i].w)
				take := min(cur, excess)
				out[i].w = int(cur - take)
				excess -= take
			}
		}
		min_total = usable
	}
	remaining := usable - min_total

	// Allocate preferred sizes in descending Ratatui strength order.
	for i in 0 ..< n {
		if remaining <= 0 {
			break
		}
		switch v in constraints[i] {
		case Length:
			want := i64(max(0, int(v)))
			take := min(want, remaining)
			out[i].w = int(take)
			remaining -= take
		case Percentage:
			pct := i64(max(0, int(v)))
			want := scaled_size(usable, pct, 100, usable)
			take := min(want, remaining)
			out[i].w = int(take)
			remaining -= take
		case Ratio:
			want := scaled_size(usable, i64(v.num), i64(v.den), usable)
			take := min(want, remaining)
			out[i].w = int(take)
			remaining -= take
		case Max:
			want := i64(max(0, int(v)))
			take := min(want, remaining)
			out[i].w = int(take)
			remaining -= take
		case Min, Fill:
		}
	}

	// Leftover space grows Min and Fill segments proportionally by weight.
	if remaining > 0 {
		total_weight: i64 = 0
		for c in constraints {
			total_weight += flex_weight(c)
		}
		if total_weight > 0 {
			assigned: i64 = 0
			for c, i in constraints {
				w := flex_weight(c)
				if w <= 0 {
					continue
				}
				share := scaled_size(remaining, w, total_weight, remaining)
				out[i].w += int(share)
				assigned += share
			}
			rest := remaining - assigned
			for rest > 0 {
				progressed := false
				for c, i in constraints {
					if rest <= 0 {
						break
					}
					if flex_weight(c) > 0 {
						out[i].w += 1
						rest -= 1
						progressed = true
					}
				}
				if !progressed {
					break
				}
			}
		}
	}

	cursor := i64(area.x)
	if dir == .Vertical {
		cursor = i64(area.y)
	}
	end := cursor + main_len
	for i in 0 ..< n {
		size := i64(max(0, out[i].w))
		if cursor > end {
			cursor = end
		}
		if size > end-cursor {
			size = end - cursor
		}
		if size < 0 {
			size = 0
		}
		if dir == .Horizontal {
			out[i] = Rect{x = clamp_to_int(cursor), y = area.y, w = int(size), h = area_h}
		} else {
			out[i] = Rect{x = area.x, y = clamp_to_int(cursor), w = area_w, h = int(size)}
		}
		cursor += size
		if i < n-1 {
			cursor += sp
		}
	}
	return n, true
}
