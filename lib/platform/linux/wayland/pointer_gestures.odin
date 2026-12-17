// zwp_pointer_gestures_v1 protocol opcodes (pointer-gestures
// spec values). The platform backend owns the mapping policy
// (swipe to wheel, pinch ignored); these constants are the
// shared wire facts. The backend binds version 2 (which adds
// the manager release request) and creates swipe and pinch
// objects for the seat pointer; hold gestures (version 3) are
// never created, so no hold events arrive.
package wayland

// Interface names.
ZWP_POINTER_GESTURES_V1_INTERFACE :: "zwp_pointer_gestures_v1"
ZWP_POINTER_GESTURE_SWIPE_V1_INTERFACE :: "zwp_pointer_gesture_swipe_v1"
ZWP_POINTER_GESTURE_PINCH_V1_INTERFACE :: "zwp_pointer_gesture_pinch_v1"
ZWP_POINTER_GESTURE_HOLD_V1_INTERFACE :: "zwp_pointer_gesture_hold_v1"

// zwp_pointer_gestures_v1 requests.
ZWP_POINTER_GESTURES_V1_REQUEST_GET_SWIPE_GESTURE :: 0
ZWP_POINTER_GESTURES_V1_REQUEST_GET_PINCH_GESTURE :: 1
ZWP_POINTER_GESTURES_V1_REQUEST_RELEASE :: 2
ZWP_POINTER_GESTURES_V1_REQUEST_GET_HOLD_GESTURE :: 3

// zwp_pointer_gesture_swipe_v1 requests and events.
ZWP_POINTER_GESTURE_SWIPE_V1_REQUEST_DESTROY :: 0
ZWP_POINTER_GESTURE_SWIPE_V1_EVENT_BEGIN :: 0
ZWP_POINTER_GESTURE_SWIPE_V1_EVENT_UPDATE :: 1
ZWP_POINTER_GESTURE_SWIPE_V1_EVENT_END :: 2

// zwp_pointer_gesture_pinch_v1 requests and events.
ZWP_POINTER_GESTURE_PINCH_V1_REQUEST_DESTROY :: 0
ZWP_POINTER_GESTURE_PINCH_V1_EVENT_BEGIN :: 0
ZWP_POINTER_GESTURE_PINCH_V1_EVENT_UPDATE :: 1
ZWP_POINTER_GESTURE_PINCH_V1_EVENT_END :: 2

// zwp_pointer_gesture_hold_v1 requests and events.
ZWP_POINTER_GESTURE_HOLD_V1_REQUEST_DESTROY :: 0
ZWP_POINTER_GESTURE_HOLD_V1_EVENT_BEGIN :: 0
ZWP_POINTER_GESTURE_HOLD_V1_EVENT_END :: 1