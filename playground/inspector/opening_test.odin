// Opening panels in the playground: partial repaints in mid-animation,
// input while a panel is on its way in, and no wake after the end.
package inspector

import "core:slice"
import "core:testing"
import ui "onaz:ui"
import dialog "onaz:ui/dialog"
import overlay "onaz:ui/overlay"

// rig_animate rebinds the rig with an animation pool and a manual clock.
rig_animate :: proc(t: ^testing.T, r: ^Rig, component: string, anims: []ui.Anim_Entry) {
	iface := ui.Text_Iface{ctx = &r.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics}
	testing.expect(t, init_with_caches(r.s, iface, component, nil, nil, anims), "init with animation")
	r.s.tt_clock_set = true
	r.s.tt_now_ms = 1000
}

// Opening_Case opens one kind of panel: a click on a node, or a key.
@(private = "file")
Opening_Case :: struct {
	component: string,
	id:        string,
	hover:     bool,
	chevron:   bool,
}

@(private = "file")
opening_cases := [?]Opening_Case {
	{component = "dropdown", id = "spec-dropdown-trigger"},
	{component = "select", id = "spec-select-trigger"},
	{component = "popover", id = "spec-popover-trigger"},
	{component = "popup", id = "spec-popup-trigger"},
	{component = "context-menu", id = "spec-context-trigger"},
	{component = "dialog", id = "spec-dialog-open"},
	{component = "toast", id = "spec-toast-info"},
	{component = "tooltip", id = "spec-tooltip-trigger", hover = true},
	{component = "refresh", id = "r-sel2"},
	{component = "combo-box", id = "spec-combo", chevron = true},
}

// opening_frame draws until the state has nothing left to apply.
@(private = "file")
opening_frame :: proc(t: ^testing.T, r: ^Rig, full: bool) {
	for _ in 0 ..< 4 {
		if full {
			_ = ui.context_damage_all(&r.s.ctx)
		}
		again, ok := draw(r.s, rig_canvas(r))
		testing.expect(t, ok, "draw")
		ack(r.s, true)
		free_all(context.temp_allocator)
		if !again {
			return
		}
	}
}

@(private = "file")
opening_open :: proc(t: ^testing.T, r: ^Rig, c: Opening_Case, full: bool) {
	rect, found := rect_of(r.s, c.id)
	if !found {
		// Below the fold of the refresh page.
		page := repaint_page_rect(r.s)
		for _ in 0 ..< 8 {
			send(t, r, ui.Pointer_Wheel{x = page.x + page.w / 2, y = page.y + page.h / 2, dy = 200})
			r.s.tt_now_ms += 500
			opening_frame(t, r, full)
			if rect, found = rect_of(r.s, c.id); found && rect.y + rect.h < r.h {
				break
			}
		}
	}
	testing.expectf(t, found, "%s: trigger", c.component)
	x, y := rect.x + rect.w / 2, rect.y + rect.h / 2
	if c.chevron {
		x = rect.x + rect.w - 6
	}
	send(t, r, ui.Pointer_Move{x = x, y = y})
	if !c.hover {
		send(t, r, ui.Pointer_Down{x = x, y = y, button = 1, serial = 7})
		send(t, r, ui.Pointer_Up{x = x, y = y, button = 1, serial = 7})
	} else {
		r.s.tt_instant = true
		opening_frame(t, r, full)
		r.s.tt_now_ms += 2
	}
	opening_frame(t, r, full)
}

@(private = "file")
opening_busy :: proc(s: ^State) -> bool {
	_, active := animation_next_frame_at(s)
	return active
}

@(test)
test_opening_panels_repaint_and_end_settled :: proc(t: ^testing.T) {
	for c in opening_cases {
		part, full, still := rig_make(t, c.component), rig_make(t, c.component), rig_make(t, c.component)
		defer rig_free(part)
		defer rig_free(full)
		defer rig_free(still)
		part_anims, full_anims: [64]ui.Anim_Entry
		rig_animate(t, part, c.component, part_anims[:])
		rig_animate(t, full, c.component, full_anims[:])
		still.s.tt_clock_set = true
		still.s.tt_now_ms = 1000
		for r, i in ([3]^Rig{part, full, still}) {
			opening_frame(t, r, i == 1)
			opening_open(t, r, c, i == 1)
		}
		testing.expectf(t, panels_opening(part.s) || c.chevron, "%s: panel is opening", c.component)
		testing.expectf(t, opening_busy(part.s), "%s: asks for a frame", c.component)
		testing.expectf(t, !slice.equal(part.pixels, still.pixels), "%s: first frame is not settled", c.component)
		for step in 0 ..< 12 {
			testing.expectf(t, slice.equal(part.pixels, full.pixels), "%s: partial repaint differs at step %d", c.component, step)
			for r, i in ([3]^Rig{part, full, still}) {
				r.s.tt_now_ms += 30
				_ = tick_animation(r.s)
				opening_frame(t, r, i == 1)
			}
		}
		testing.expectf(t, slice.equal(part.pixels, still.pixels), "%s: ends on the settled drawing", c.component)
		testing.expectf(t, !panels_opening(part.s), "%s: no panel is opening", c.component)
		testing.expectf(t, !opening_busy(part.s) && !tick_animation(part.s), "%s: no wake after the end", c.component)
	}
}

@(test)
test_click_while_a_panel_opens :: proc(t: ^testing.T) {
	r := rig_make(t, "dialog")
	defer rig_free(r)
	anims: [64]ui.Anim_Entry
	rig_animate(t, r, "dialog", anims[:])
	opening_frame(t, r, false)
	opening_open(t, r, {component = "dialog", id = "spec-dialog-open"}, false)
	testing.expect(t, dialog.opening(&r.s.data.dialog) && dialog.opacity(&r.s.data.dialog) == 0, "dialog at its first frame")
	button := r.s.data.dialog.primary_r
	x, y := button.x + button.w / 2, button.y + button.h / 2
	send(t, r, ui.Pointer_Down{x = x, y = y, button = 1, serial = 7})
	send(t, r, ui.Pointer_Up{x = x, y = y, button = 1, serial = 7})
	testing.expect(t, !dialog.is_open(&r.s.data.dialog), "click on the opening dialog works")
	testing.expect(t, !dialog.opening(&r.s.data.dialog), "a closed dialog asks for nothing")

	menu := rig_make(t, "dropdown")
	defer rig_free(menu)
	menu_anims: [64]ui.Anim_Entry
	rig_animate(t, menu, "dropdown", menu_anims[:])
	opening_frame(t, menu, false)
	opening_open(t, menu, {component = "dropdown", id = "spec-dropdown-trigger"}, false)
	testing.expect(t, overlay.opening(&menu.s.ov), "menu is opening")
	row := menu.s.ov.row0
	x, y = row.x + row.w / 2, row.y + row.h / 2
	send(t, menu, ui.Pointer_Down{x = x, y = y, button = 1, serial = 7})
	send(t, menu, ui.Pointer_Up{x = x, y = y, button = 1, serial = 7})
	testing.expect(t, !overlay.is_open(&menu.s.ov), "click on the opening menu works")
}
