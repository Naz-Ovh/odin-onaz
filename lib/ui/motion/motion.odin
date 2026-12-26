// Animation timing for onaz:ui: ready easing curves, custom CSS
// cubic-bezier curves and the three theme speeds. Pure math: no
// allocation, no OS code, no dependency on onaz:ui.
package motion

// Default times in milliseconds (docs/design/final-style.md).
FAST_MS :: i32(90) // hover, press, focus, checkbox and radio fill
MID_MS :: i32(140) // menus and toggles
SLOW_MS :: i32(220) // dialogs and progress

// Ease names a ready curve. Default is cubic-bezier(0.2, 0.8, 0.2, 1).
Ease :: enum u8 {
	Default,
	Linear,
	Ease,
	Ease_In,
	Ease_Out,
	Ease_In_Out,
	In_Sine,
	Out_Sine,
	In_Out_Sine,
	In_Quad,
	Out_Quad,
	In_Out_Quad,
	In_Cubic,
	Out_Cubic,
	In_Out_Cubic,
	In_Quart,
	Out_Quart,
	In_Out_Quart,
	In_Expo,
	Out_Expo,
	In_Out_Expo,
	In_Circ,
	Out_Circ,
	In_Back,
	Out_Back,
	In_Out_Back,
	Spring_Soft,
	Spring_Bouncy,
	Bounce,
	Steps_4,
}

// Curve is a CSS cubic-bezier from (0,0) to (1,1); all zero means not set.
Curve :: struct {
	x1, y1, x2, y2: f32,
}

// Motion is one transition's shape and time. ms 0 takes the default
// time and a negative ms is instant; a set curve wins over ease.
Motion :: struct {
	ease:  Ease,
	curve: Curve,
	ms:    i32,
}

// Set holds the three speeds of a theme; zero is 90, 140 and 220 ms
// with the Default ease.
Set :: struct {
	fast, mid, slow: Motion,
}

// merged fills the unset time and the unset shape of over from base.
merged :: proc "contextless" (over, base: Motion) -> Motion {
	out := over
	if over.ms == 0 {
		out.ms = base.ms
	}
	if over.curve == {} && over.ease == .Default {
		out.ease = base.ease
		out.curve = base.curve
	}
	return out
}

// duration_ns is the transition time in nanoseconds; 0 means instant.
duration_ns :: proc "contextless" (m: Motion, default_ms: i32) -> u64 {
	ms := m.ms if m.ms != 0 else default_ms
	if ms <= 0 {
		return 0
	}
	return u64(ms) * 1_000_000
}
