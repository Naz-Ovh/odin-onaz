// wl_touch protocol opcodes (Wayland spec values). The platform
// backend owns the mapping policy (primary point to pointer
// events); these constants are the shared wire facts.
package wayland

// Interface name.
WL_TOUCH_INTERFACE :: "wl_touch"

// wl_touch requests. RELEASE exists since version 3.
WL_TOUCH_REQUEST_RELEASE :: 0

// wl_touch events. SHAPE and ORIENTATION exist since versions
// 2 and 6; the backend parses and ignores them.
WL_TOUCH_EVENT_DOWN :: 0
WL_TOUCH_EVENT_UP :: 1
WL_TOUCH_EVENT_MOTION :: 2
WL_TOUCH_EVENT_FRAME :: 3
WL_TOUCH_EVENT_CANCEL :: 4
WL_TOUCH_EVENT_SHAPE :: 5
WL_TOUCH_EVENT_ORIENTATION :: 6