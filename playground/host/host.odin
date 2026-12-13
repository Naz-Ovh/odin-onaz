package host

import "onaz:ui"

// Kind identifies which payload an Event carries.
Kind :: enum {
	Input,
	Frame,
	Timer,
	Quit,
}

Titlebar :: enum {
	Custom,
	Native,
}

// Window_Options selects titlebar negotiation and resizability.
// The zero value is Custom/not-resizable; open defaults to
// Custom/resizable when omitted.
Window_Options :: struct {
	titlebar:   Titlebar,
	resizable:  bool,
}

// Event is one host delivery: input for the UI core, a frame
// opportunity, a one-shot timer expiry, or a compositor close
// request. For Input, text bytes stay valid until the next call
// to next/next_timeout.
Event :: struct {
	kind:  Kind,
	input: ui.Event,
}
