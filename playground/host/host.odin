package host

import "base:runtime"
import "onaz:gfx/canvas"
import plat "onaz:platform"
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
	titlebar:  Titlebar,
	resizable: bool,
}

// Event is one host delivery: input for the UI core, a frame
// opportunity, a one-shot timer expiry, or a compositor close
// request. For Input, text bytes stay valid until the next call
// to next/next_timeout.
Event :: struct {
	kind:  Kind,
	input: ui.Event,
}

HOST_QUEUE_CAP :: 64
HOST_TEXT_CAP :: 512

Host_Queue_Entry :: struct {
	ev:       Event,
	text:     [HOST_TEXT_CAP]byte,
	text_len: int,
}

// Host is the thin playground window host: one onaz:platform
// window plus a translation queue. The zero value is valid and
// safe to close; open fills it in place.
Host :: struct {
	opened:           bool,
	allocator:        runtime.Allocator,
	platform:         ^plat.Platform,
	window:           plat.Window_Handle,
	resizable:        bool,
	drag_rect:        canvas.Rect,
	custom_cached:    bool,
	maximized_cached: bool,
	configured:       bool,
	pixels:           []u32,
	phys_w:           i32,
	phys_h:           i32,
	pend_phys_w:      i32,
	pend_phys_h:      i32,
	phys_pending:     bool,
	drawing:          bool,
	ime_rect:         canvas.Rect,
	ime_enabled:      bool,
	ime_synced:       bool,
	queue:            [HOST_QUEUE_CAP]Host_Queue_Entry,
	queue_head:       int,
	queue_count:      int,
}
