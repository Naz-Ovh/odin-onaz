// wl_output protocol opcodes (Wayland spec values). The platform
// backend owns the tracking policy (which output a window is on,
// which scale wins); these constants are the shared wire facts,
// mirroring popup.odin and data_device.odin.
package wayland

// Interface name.
WL_OUTPUT_INTERFACE :: "wl_output"

// wl_output requests. RELEASE exists since version 3; this
// backend binds version 4 (for the name/description events) and
// releases removed outputs.
WL_OUTPUT_REQUEST_RELEASE :: 0

// wl_output events.
WL_OUTPUT_EVENT_GEOMETRY :: 0
WL_OUTPUT_EVENT_MODE :: 1
WL_OUTPUT_EVENT_DONE :: 2
WL_OUTPUT_EVENT_SCALE :: 3
WL_OUTPUT_EVENT_NAME :: 4
WL_OUTPUT_EVENT_DESCRIPTION :: 5

// wl_output.mode flag bit: this is the current mode.
WL_OUTPUT_MODE_CURRENT :: 0x1