// Repaint oracle: a page that repaints only its damage must show the
// same pixels as a page that repaints everything, after every event.
package inspector

import "core:fmt"
import "core:slice"
import "core:testing"
import "onaz:gfx/canvas"
import ui "onaz:ui"

// Raise it for a deep run: -define:REPAINT_STEPS=600 -o:speed.
// Every run has another seed, so the short default still covers new
// moves over time.
REPAINT_STEPS :: #config(REPAINT_STEPS, 12)

// Repaint_Input selects how much of the input space a run covers.
Repaint_Input :: enum {
	Hover,
	Mouse,
}

// Repaint_Pointer is the pointer state that random events move.
Repaint_Pointer :: struct {
	x, y: i32,
	down: bool,
}

// Repaint_Rng is a small local generator seeded from t.seed so
// repeated runs can be made deterministic with
// -define:ODIN_TEST_RANDOM_SEED=<n> without touching global rand.
Repaint_Rng :: struct {
	state: u64,
}

repaint_rand :: proc(rng: ^Repaint_Rng, mod: u32) -> u32 {
	rng.state = rng.state * 6364136223846793005 + 1442695040888963407
	return u32((rng.state >> 32) % u64(mod))
}

Repaint_Target :: struct {
	rect: canvas.Rect,
	kind: ui.Kind,
}

Repaint_Targets :: struct {
	items: [512]Repaint_Target,
	n:     int,
}

repaint_target_kind :: proc(n: ^ui.Node) -> bool {
	switch n.kind {
	case .Button, .Checkbox, .Text_Field, .Progress, .Toggle, .Radio, .Slider,
	     .Tabs, .Split_Pane, .Icon_Button, .List, .Table, .File_Picker,
	     .Text_Area, .Canvas_View, .Menu_Bar, .Chip, .Segmented,
	     .Select_Button, .Nav_Row, .Toggle_Switch, .Stepper, .Search_Field,
	     .Number_Input, .Combo_Box, .Tree_View, .Collapsing_Header, .Image,
	     .Spacer, .Separator:
		return true
	case .Root, .Column, .Row, .Scroll_Area, .Label, .Button_Group,
	     .Container, .Card, .Group_Box, .Grid, .Center, .Stack, .Spinner,
	     .Settings_Card, .Settings_Row:
		return false
	}
	return false
}

// repaint_under reports whether node idx is inside root's subtree.
repaint_under :: proc(s: ^State, idx: int, root: int) -> bool {
	for p := i32(idx); p >= 0; {
		if int(p) == root {
			return true
		}
		if p == 0 {
			break
		}
		p = s.ctx.nodes[p].c_parent
	}
	return false
}

// repaint_collect_targets gathers the visible leaf/control rects of
// the preview and properties (not the nav) so random moves land on
// small parts such as a stepper zone, segment or file-picker browse.
@(require_results)
repaint_collect_targets :: proc(s: ^State) -> Repaint_Targets {
	targets: Repaint_Targets
	preview := find_node(s, "preview")
	props := find_node(s, "props")
	if preview < 0 && props < 0 {
		return targets
	}
	for i in 0 ..< len(s.ctx.nodes) {
		if targets.n >= len(targets.items) {
			break
		}
		n := &s.ctx.nodes[i]
		if !n.used || n.staged_new || !n.c_visible || n.c_disabled {
			continue
		}
		if !repaint_target_kind(n) {
			continue
		}
		if (preview < 0 || !repaint_under(s, i, preview)) &&
		   (props < 0 || !repaint_under(s, i, props)) {
			continue
		}
		vis := canvas.intersect(n.c_rect, n.c_clip)
		if vis.w <= 0 || vis.h <= 0 {
			continue
		}
		targets.items[targets.n] = Repaint_Target{rect = vis, kind = n.kind}
		targets.n += 1
	}
	return targets
}

// repaint_page_rect is the preview/properties area (not the nav or
// chrome) so random moves stay on the page under test.
@(require_results)
repaint_page_rect :: proc(s: ^State) -> canvas.Rect {
	preview := find_node(s, "preview")
	if preview >= 0 {
		r := s.ctx.nodes[preview].c_rect
		if r.w > 0 && r.h > 0 {
			return r
		}
	}
	return {0, 0, i32(W), i32(H)}
}

// repaint_event picks the next random event. Target moves land on
// the page's visible controls; short and random moves explore the
// preview/properties only and stay moves, so Mouse clicks toggle on
// controls rather than accidentally changing page or table headers.
repaint_event :: proc(s: ^State, input_kind: Repaint_Input, p: ^Repaint_Pointer, rng: ^Repaint_Rng) -> ui.Event {
	roll := repaint_rand(rng, 10)
	targets := repaint_collect_targets(s)
	force_move := false
	if roll < 6 && targets.n > 0 {
		tgt := targets.items[repaint_rand(rng, u32(targets.n))]
		r := tgt.rect
		if tgt.kind == .Table && r.h > 36 {
			// Target the table body rows, not the non-hover header.
			cut := min(r.h - 12, 28)
			r.y += cut
			r.h -= cut
		}
		style := repaint_rand(rng, 4)
		switch style {
		case 0:
			span := min(r.w, 12)
			p.x = r.x + i32(repaint_rand(rng, u32(max(1, span))))
			p.y = r.y + i32(repaint_rand(rng, u32(r.h)))
		case 1:
			span := min(r.w, 12)
			p.x = r.x + r.w - 1 - i32(repaint_rand(rng, u32(max(1, span))))
			p.y = r.y + i32(repaint_rand(rng, u32(r.h)))
		case 2:
			p.x = r.x + r.w / 2
			p.y = r.y + r.h / 2
		case 3:
			p.x = r.x + i32(repaint_rand(rng, u32(r.w)))
			p.y = r.y + i32(repaint_rand(rng, u32(r.h)))
		}
	} else if roll < 8 {
		// Short moves keep crossing rows/segments/zones of one control.
		page := repaint_page_rect(s)
		p.x = clamp(p.x + i32(repaint_rand(rng, 61)) - 30, page.x, page.x + page.w - 1)
		p.y = clamp(p.y + i32(repaint_rand(rng, 31)) - 15, page.y, page.y + page.h - 1)
		force_move = true
	} else {
		page := repaint_page_rect(s)
		p.x = page.x + i32(repaint_rand(rng, u32(page.w)))
		p.y = page.y + i32(repaint_rand(rng, u32(page.h)))
		force_move = true
	}
	x, y := p.x, p.y
	if input_kind == .Mouse && !force_move {
		switch repaint_rand(rng, 8) {
		case 0, 1:
			p.down = !p.down
			if p.down {
				return ui.Pointer_Down{x = x, y = y, button = 1, serial = 7}
			}
			return ui.Pointer_Up{x = x, y = y, button = 1, serial = 7}
		case 2:
			return ui.Pointer_Wheel{x = x, y = y, dy = i32(repaint_rand(rng, 161)) - 80}
		}
	}
	return ui.Pointer_Move{x = x, y = y}
}

// repaint_run drives a partial and a full page with equal events and
// returns the first step whose pixels differ, or -1.
@(require_results)
repaint_run :: proc(t: ^testing.T, component: string, input_kind: Repaint_Input, seed: u64) -> (step: int, x: i32, y: i32) {
	part := rig_make(t, component)
	defer rig_free(part)
	full := rig_make(t, component)
	defer rig_free(full)
	rigs := [2]^Rig{part, full}
	// With a pool, fades and opening panels are caught in mid-animation.
	anims: [2][64]ui.Anim_Entry
	for r, i in rigs {
		rig_animate(t, r, component, anims[i][:])
	}
	rng := Repaint_Rng{state = seed}
	pointer: Repaint_Pointer
	for i in 0 ..< REPAINT_STEPS {
		ev := ui.Event(ui.Pointer_Move{x = 0, y = 0})
		if i > 0 {
			ev = repaint_event(part.s, input_kind, &pointer, &rng)
		}
		advance := u64(repaint_rand(&rng, 120))
		for r in rigs {
			r.s.tt_now_ms += advance
			if i > 0 {
				_ = input(r.s, ev)
			}
			if r == full && i > 0 {
				_ = ui.context_damage_all(&r.s.ctx)
			}
			_, ok := draw(r.s, rig_canvas(r))
			testing.expectf(t, ok, "%s: draw", component)
			ack(r.s, true)
			free_all(context.temp_allocator)
		}
		if slice.equal(part.pixels, full.pixels) {
			continue
		}
		for px, k in part.pixels {
			if px != full.pixels[k] {
				return i, i32(k) % part.w, i32(k) / part.w
			}
		}
	}
	return -1, 0, 0
}

@(test)
test_partial_repaint_matches_full_repaint :: proc(t: ^testing.T) {
	for name, ci in component_names {
		for kind in Repaint_Input {
			seed := t.seed ~ (u64(ci + 1) * 0x9e37_79b9_7f4a_7c15) ~
				(u64(int(kind) + 1) * 0xc2b2_ae3d_27d4_eb4f)
			step, x, y := repaint_run(t, name, kind, seed)
			testing.expect(t, step < 0, fmt.tprintf("%s/%v: pixels differ at step %d, x=%d y=%d", name, kind, step, x, y))
		}
	}
}
