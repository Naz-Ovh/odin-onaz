package host

import "onaz:ui"

// Kind identifies which payload an Event carries.
Kind :: enum {
	Input,
	Frame,
	Quit,
}

// Event is one host delivery: input for the UI core, a frame
// opportunity, or a compositor close request. For Input, text
// bytes stay valid until the next call to next.
Event :: struct {
	kind:  Kind,
	input: ui.Event,
}
