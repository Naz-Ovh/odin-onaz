// The button and focus ring of floating panels (popups and dialogs), which
// paint outside the widget tree but must look like its buttons.
package ui

import "onaz:gfx/canvas"
import theme "onaz:ui/theme"

// Panel_Button is the colours of one panel button.
Panel_Button :: struct {
	fill, border, bottom, ink: canvas.Color,
}

// panel_button_look resolves a button as paint_button does: primary and
// danger are filled and outlined with their fill.
panel_button_look :: proc(th: theme.Theme, primary, danger, pressed, hovered: bool) -> (look: Panel_Button) {
	t := th
	switch {
	case primary && !danger:
		look.fill = th.accent
		if pressed {
			look.fill = th.accent_hover if u32(th.accent_hover) != 0 else shade(th.accent, 85, 100)
		} else if hovered {
			look.fill = th.accent_hover if u32(th.accent_hover) != 0 else tint(th.accent, 10)
		}
		look.ink = th.accent_text
		if theme.contrast_ratio(look.ink, look.fill) < 4.5 {
			look.ink = theme.on_accent_ink(look.fill)
		}
	case danger:
		base := th.danger_bg if u32(th.danger_bg) != 0 else th.surface
		look.fill = shade(base, 85, 100) if pressed else (tint(base, 10) if hovered else base)
		look.ink = theme.on_danger_of(&t)
	case:
		look.fill = th.pressed if pressed else (th.hover if hovered else theme.control_bg_of(&t))
		look.ink = th.text
		look.bottom = th.border_bottom if u32(th.border_bottom) != 0 else th.border
		look.border = look.bottom if pressed else theme.line_strong_of(&t)
		return
	}
	// A plain theme has square corners and no filled outline.
	look.border, look.bottom = look.fill, look.fill
	return
}

// Panel_Ring is the focus ring stroke of one panel control.
Panel_Ring :: struct {
	rect:          canvas.Rect,
	radius, width: i32,
	color:         canvas.Color,
}

// panel_focus_ring places the ring outside rect as the widget focus ring
// is; on a fill too close to the focus tone it takes the ink instead.
panel_focus_ring :: proc(th: theme.Theme, rect: canvas.Rect, radius: i32, fill: canvas.Color, filled: bool, scale: i32) -> Panel_Ring {
	bw := max(1, scale_at(scale, BORDER_W))
	ring := max(2 * bw, scale_at(scale, th.focus_ring_w))
	outer := ring - bw
	color := th.focus
	if th.focus_gap > 0 {
		outer = scale_at(scale, th.focus_gap) + ring
	} else if u32(color) >> 24 != 0 && u32(fill) >> 24 != 0 && colors_close(color, fill) {
		color = th.accent_text if filled else th.text
	}
	return {inset_rect(rect, -outer), radius + outer, ring, color}
}
