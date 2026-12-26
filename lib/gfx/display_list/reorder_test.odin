#+build !js
// Reordering damage checks: moving, inserting, removing and swapping
// commands must not report the whole screen changed.
package display_list

import "core:testing"
import "onaz:gfx/canvas"

@(private)
Reorder_Kind :: enum {
	Move_To_Front,
	Insert_Middle,
	Remove_Middle,
	Swap,
}

@(private)
reorder_item_rect :: proc(i: int) -> canvas.Rect {
	return {8 + i32(i % 20) * 19, 8 + i32(i / 20) * 20, 8, 8}
}

@(private)
reorder_record :: proc(l: ^List, kind: Reorder_Kind) {
	W :: 400
	H :: 100
	begin(l, W, H)
	write_item :: proc(l: ^List, i: int) {
		color := canvas.rgba(u8(20 + i * 5), u8(40 + i * 3), u8(60 + i * 7), 255)
		fill_rect(l, reorder_item_rect(i), color)
	}
	switch kind {
	case .Move_To_Front:
		for i in 0 ..< 40 {
			if i == 0 {
				write_item(l, 39)
			} else {
				write_item(l, i - 1)
			}
		}
	case .Insert_Middle:
		for i in 0 ..< 41 {
			if i == 20 {
				fill_rect(l, {200, 80, 8, 8}, canvas.rgba(250, 250, 250, 255))
			} else {
				write_item(l, i if i < 20 else i - 1)
			}
		}
	case .Remove_Middle:
		for i in 0 ..< 39 {
			write_item(l, i if i < 20 else i + 1)
		}
	case .Swap:
		for i in 0 ..< 40 {
			if i == 10 {
				write_item(l, 11)
			} else if i == 11 {
				write_item(l, 10)
			} else {
				write_item(l, i)
			}
		}
	}
}

@(test)
test_reordering_does_not_damage_whole_screen :: proc(t: ^testing.T) {
	for kind in ([4]Reorder_Kind{.Move_To_Front, .Insert_Middle, .Remove_Middle, .Swap}) {
		l: List
		init(&l)
		pixels: [400 * 100]u32
		c := canvas.canvas_make(pixels[:], 400, 100, 400)
		store: [64]canvas.Rect
		d: canvas.Damage
		testing.expect_value(t, canvas.damage_init(&d, store[:], 400, 100), canvas.Damage_Error.None)
		begin(&l, 400, 100)
		for i in 0 ..< 40 {
			color := canvas.rgba(u8(20 + i * 5), u8(40 + i * 3), u8(60 + i * 7), 255)
			fill_rect(&l, reorder_item_rect(i), color)
		}
		// Base frame: record directly above, then paint and commit it.
		testing.expect_value(t, changed(&l, &d), Error.None)
		testing.expect_value(t, paint(&l, &c, canvas.damage_rects(&d)), Error.None)
		commit(&l)
		testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)
		reorder_record(&l, kind)
		testing.expect_value(t, changed(&l, &d), Error.None)
		area: i64
		for r in canvas.damage_rects(&d) {
			area += i64(r.w) * i64(r.h)
		}
		testing.expectf(t, area > 0 && area <= 64, "%v changed area %d", kind, area)
		destroy(&l)
	}
}

@(private)
RR_COLS :: 50

@(private)
Order_Scenario :: enum {
	Distant_Swap,
	First_To_End,
	Last_To_Front,
	Reversed,
}

@(private)
rr_rect :: proc(i: int) -> canvas.Rect {
	return {4 + i32(i % RR_COLS) * 12, 4 + i32(i / RR_COLS) * 12, 8, 8}
}

@(private)
rr_color :: proc(i: int) -> canvas.Color {
	return canvas.rgba(u8(20 + i * 7), u8(40 + i * 13), u8(60 + i * 17), 255)
}

@(private)
rr_write :: proc(l: ^List, i: int) {
	fill_rect(l, rr_rect(i), rr_color(i))
}

@(private)
rr_record :: proc(l: ^List, count: int, scenario: Order_Scenario) {
	rows := (count + RR_COLS - 1) / RR_COLS
	w := i32(4 + RR_COLS * 12)
	h := i32(4 + rows * 12)
	begin(l, w, h)
	switch scenario {
	case .Distant_Swap:
		a := 5
		b := (count * 9) / 10
		for i in 0 ..< count {
			switch i {
			case a:
				rr_write(l, b)
			case b:
				rr_write(l, a)
			case:
				rr_write(l, i)
			}
		}
	case .First_To_End:
		for i in 1 ..< count + 1 {
			rr_write(l, i % count)
		}
	case .Last_To_Front:
		rr_write(l, count - 1)
		for i in 0 ..< count - 1 {
			rr_write(l, i)
		}
	case .Reversed:
		for i := count - 1; i >= 0; i -= 1 {
			rr_write(l, i)
		}
	}
}

@(test)
test_reorder_damage_exact_for_large_lists :: proc(t: ^testing.T) {
	for count in ([3]int{20, 100, 1000}) {
		for scenario in ([4]Order_Scenario{
			.Distant_Swap, .First_To_End, .Last_To_Front, .Reversed,
		}) {
			l: List
			init(&l)
			rows := (count + RR_COLS - 1) / RR_COLS
			w := i32(4 + RR_COLS * 12)
			h := i32(4 + rows * 12)
			store: [2048]canvas.Rect
			d: canvas.Damage
			testing.expect_value(t, canvas.damage_init(&d, store[:], w, h), canvas.Damage_Error.None)
			begin(&l, w, h)
			for i in 0 ..< count {
				rr_write(&l, i)
			}
			testing.expect_value(t, changed(&l, &d), Error.None)
			commit(&l)
			_ = canvas.damage_reset(&d)
			rr_record(&l, count, scenario)
			testing.expect_value(t, changed(&l, &d), Error.None)
			area: i64
			for r in canvas.damage_rects(&d) {
				area += i64(r.w) * i64(r.h)
			}
			expected: i64 = 64
			switch scenario {
			case .Distant_Swap:
				expected = 128
			case .First_To_End, .Last_To_Front:
				expected = 64
			case .Reversed:
				expected = i64(count - 1) * 64
			}
			testing.expectf(t, area == expected,
				"count %d scenario %v damaged %d, expected %d", count, scenario, area, expected)
			destroy(&l)
		}
	}
}
