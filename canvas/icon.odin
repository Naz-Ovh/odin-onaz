// Adapted from opaste (clipboard-manager/src/render/icon.odin); see README.md.
package canvas

// Gear teeth from radius 7.5 to 10 around (12, 12), every 45 degrees, on the 24-unit grid.
@(private = "file", rodata)
gear_teeth := [8][2][2]f32 {
	{{19.5, 12}, {22, 12}},
	{{17.303301, 17.303301}, {19.071068, 19.071068}},
	{{12, 19.5}, {12, 22}},
	{{6.696699, 17.303301}, {4.928932, 19.071068}},
	{{4.5, 12}, {2, 12}},
	{{6.696699, 6.696699}, {4.928932, 4.928932}},
	{{12, 4.5}, {12, 2}},
	{{17.303301, 6.696699}, {19.071068, 4.928932}},
}

// Icons drawn from strokes on a 24-unit design grid.
Icon :: enum u8 {
	Search,
	Settings,
	Back,
	Trash,
	Pin,
	Image,
	Play,
	Folder,
	File,
	Files,
	Folder_Small,
}

// Draws an icon scaled into a square box of size pixels at (x, y).
draw_icon :: proc(c: ^Canvas, icon: Icon, x, y, size: i32, color: Color) {
	if size <= 0 || u32(color) >> 24 == 0 {
		return
	}
	k := f32(size) / 24
	ox, oy := f32(x), f32(y)
	switch icon {
	case .Search:
		width := max(f32(2) * k, 1)
		stroke_circle(c, ox + 11 * k, oy + 11 * k, 7 * k, width, color)
		stroke_line(c, ox + 20 * k, oy + 20 * k, ox + 16 * k, oy + 16 * k, width, color)
	case .Settings:
		width := max(f32(1.8) * k, 1)
		stroke_circle(c, ox + 12 * k, oy + 12 * k, 3 * k, width, color)
		stroke_circle(c, ox + 12 * k, oy + 12 * k, 7.5 * k, width, color)
		for tooth in gear_teeth {
			a, b := tooth[0], tooth[1]
			stroke_line(c, ox + a.x * k, oy + a.y * k, ox + b.x * k, oy + b.y * k, width, color)
		}
	case .Back:
		width := max(f32(2) * k, 1)
		pts := [?][2]f32{{15, 5}, {8, 12}, {15, 19}}
		pts_scaled: [len(pts)][2]f32
		for p, i in pts {
			pts_scaled[i] = {ox + p[0] * k, oy + p[1] * k}
		}
		stroke_polyline(c, pts_scaled[:], width, color, false)
	case .Trash:
		width := max(f32(1.8) * k, 1)
		stroke_line(c, ox + 4 * k, oy + 7 * k, ox + 20 * k, oy + 7 * k, width, color)
		stroke_line(c, ox + 10 * k, oy + 11 * k, ox + 10 * k, oy + 17 * k, width, color)
		stroke_line(c, ox + 14 * k, oy + 11 * k, ox + 14 * k, oy + 17 * k, width, color)
		body := [?][2]f32{{6, 7}, {7, 20}, {17, 20}, {18, 7}}
		body_scaled: [len(body)][2]f32
		for p, i in body {
			body_scaled[i] = {ox + p[0] * k, oy + p[1] * k}
		}
		stroke_polyline(c, body_scaled[:], width, color, false)
		lid := [?][2]f32{{9, 7}, {9, 4}, {15, 4}, {15, 7}}
		lid_scaled: [len(lid)][2]f32
		for p, i in lid {
			lid_scaled[i] = {ox + p[0] * k, oy + p[1] * k}
		}
		stroke_polyline(c, lid_scaled[:], width, color, false)
	case .Pin:
		width := max(f32(2) * k, 1)
		stroke_line(c, ox + 12 * k, oy + 17 * k, ox + 12 * k, oy + 22 * k, width, color)
		pts := [?][2]f32{{9, 3}, {15, 3}, {14, 9}, {17, 13}, {7, 13}, {10, 9}}
		pts_scaled: [len(pts)][2]f32
		for p, i in pts {
			pts_scaled[i] = {ox + p[0] * k, oy + p[1] * k}
		}
		stroke_polyline(c, pts_scaled[:], width, color, true)
	case .Image:
		width := max(f32(1.6) * k, 1)
		frame := [?][2]f32{{3, 4}, {21, 4}, {21, 20}, {3, 20}}
		frame_scaled: [len(frame)][2]f32
		for p, i in frame {
			frame_scaled[i] = {ox + p[0] * k, oy + p[1] * k}
		}
		stroke_polyline(c, frame_scaled[:], width, color, true)
		stroke_circle(c, ox + 9 * k, oy + 10 * k, 2 * k, width, color)
		mountain := [?][2]f32{{21, 16}, {16, 11}, {7, 20}}
		mountain_scaled: [len(mountain)][2]f32
		for p, i in mountain {
			mountain_scaled[i] = {ox + p[0] * k, oy + p[1] * k}
		}
		stroke_polyline(c, mountain_scaled[:], width, color, false)
	case .Play:
		fill_triangle(
			c,
			{ox + 8 * k, oy + 5.5 * k},
			{ox + 8 * k, oy + 18.5 * k},
			{ox + 19 * k, oy + 12 * k},
			color,
		)
	case .Folder:
		width := max(f32(1.7) * k, 1)
		pts := [?][2]f32{{3, 6}, {9, 6}, {11, 8}, {21, 8}, {21, 19}, {3, 19}}
		pts_scaled: [len(pts)][2]f32
		for p, i in pts {
			pts_scaled[i] = {ox + p[0] * k, oy + p[1] * k}
		}
		stroke_polyline(c, pts_scaled[:], width, color, true)
	case .Folder_Small:
		width := max(f32(2) * k, 1)
		pts := [?][2]f32{{3, 6}, {9, 6}, {11, 8}, {21, 8}, {21, 19}, {3, 19}}
		pts_scaled: [len(pts)][2]f32
		for p, i in pts {
			pts_scaled[i] = {ox + p[0] * k, oy + p[1] * k}
		}
		stroke_polyline(c, pts_scaled[:], width, color, true)
	case .File:
		width := max(f32(1.7) * k, 1)
		outline := [?][2]f32{{6, 3}, {14, 3}, {18, 7}, {18, 21}, {6, 21}}
		outline_scaled: [len(outline)][2]f32
		for p, i in outline {
			outline_scaled[i] = {ox + p[0] * k, oy + p[1] * k}
		}
		stroke_polyline(c, outline_scaled[:], width, color, true)
		fold := [?][2]f32{{14, 3}, {14, 7}, {18, 7}}
		fold_scaled: [len(fold)][2]f32
		for p, i in fold {
			fold_scaled[i] = {ox + p[0] * k, oy + p[1] * k}
		}
		stroke_polyline(c, fold_scaled[:], width, color, false)
	case .Files:
		width := max(f32(1.7) * k, 1)
		pts := [?][2]f32{{8, 6}, {16, 6}, {19, 9}, {19, 21}, {8, 21}}
		pts_scaled: [len(pts)][2]f32
		for p, i in pts {
			pts_scaled[i] = {ox + p[0] * k, oy + p[1] * k}
		}
		stroke_polyline(c, pts_scaled[:], width, color, true)
		stroke_line(c, ox + 5 * k, oy + 3 * k, ox + 13 * k, oy + 3 * k, width, color)
		stroke_line(c, ox + 5 * k, oy + 3 * k, ox + 5 * k, oy + 18 * k, width, color)
	}
}
