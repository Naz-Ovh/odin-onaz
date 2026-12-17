// xdg_popup and xdg_positioner protocol opcodes (xdg-shell spec
// values). The platform backend owns the policy (which anchor,
// when to grab); these constants are the shared wire facts,
// mirroring data_device.odin.
package wayland

// Interface names.
XDG_POSITIONER_INTERFACE :: "xdg_positioner"
XDG_POPUP_INTERFACE :: "xdg_popup"

// xdg_wm_base requests used for popups (create_positioner is
// shared with the toplevel path bindings in wire_linux.odin's
// sibling files; get_xdg_surface lives there too).
XDG_WM_BASE_REQUEST_CREATE_POSITIONER :: 1

// xdg_surface requests.
XDG_SURFACE_REQUEST_GET_POPUP :: 2

// xdg_positioner requests.
XDG_POSITIONER_REQUEST_DESTROY :: 0
XDG_POSITIONER_REQUEST_SET_SIZE :: 1
XDG_POSITIONER_REQUEST_SET_ANCHOR_RECT :: 2
XDG_POSITIONER_REQUEST_SET_ANCHOR :: 3
XDG_POSITIONER_REQUEST_SET_GRAVITY :: 4
XDG_POSITIONER_REQUEST_SET_CONSTRAINT_ADJUSTMENT :: 5
XDG_POSITIONER_REQUEST_SET_OFFSET :: 6
XDG_POSITIONER_REQUEST_SET_REACTIVE :: 7
XDG_POSITIONER_REQUEST_SET_PARENT_SIZE :: 8
XDG_POSITIONER_REQUEST_SET_PARENT_CONFIGURE :: 9

// xdg_popup requests.
XDG_POPUP_REQUEST_DESTROY :: 0
XDG_POPUP_REQUEST_GRAB :: 1

// xdg_popup events.
XDG_POPUP_EVENT_CONFIGURE :: 0
XDG_POPUP_EVENT_POPUP_DONE :: 1
XDG_POPUP_EVENT_REPOSITIONED :: 2

// xdg_positioner anchor enum values.
POSITIONER_ANCHOR_NONE :: 0
POSITIONER_ANCHOR_TOP :: 1
POSITIONER_ANCHOR_BOTTOM :: 2
POSITIONER_ANCHOR_LEFT :: 3
POSITIONER_ANCHOR_RIGHT :: 4
POSITIONER_ANCHOR_TOP_LEFT :: 5
POSITIONER_ANCHOR_BOTTOM_LEFT :: 6
POSITIONER_ANCHOR_TOP_RIGHT :: 7
POSITIONER_ANCHOR_BOTTOM_RIGHT :: 8

// xdg_positioner gravity enum values. The names describe
// where the popup sits relative to the anchor point: gravity
// bottom_right places the popup below-right of the point
// (its top-left corner on the point), gravity top places it
// above the point, and so on.
POSITIONER_GRAVITY_NONE :: 0
POSITIONER_GRAVITY_TOP :: 1
POSITIONER_GRAVITY_BOTTOM :: 2
POSITIONER_GRAVITY_LEFT :: 3
POSITIONER_GRAVITY_RIGHT :: 4
POSITIONER_GRAVITY_TOP_LEFT :: 5
POSITIONER_GRAVITY_BOTTOM_LEFT :: 6
POSITIONER_GRAVITY_TOP_RIGHT :: 7
POSITIONER_GRAVITY_BOTTOM_RIGHT :: 8

// xdg_positioner constraint_adjustment bitmask values.
POSITIONER_CONSTRAINT_SLIDE_X :: 0x1
POSITIONER_CONSTRAINT_SLIDE_Y :: 0x2
POSITIONER_CONSTRAINT_FLIP_X :: 0x4
POSITIONER_CONSTRAINT_FLIP_Y :: 0x8
POSITIONER_CONSTRAINT_RESIZE_X :: 0x10
POSITIONER_CONSTRAINT_RESIZE_Y :: 0x20
