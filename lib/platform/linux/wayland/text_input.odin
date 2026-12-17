// zwp_text_input_v3 protocol opcodes (text-input-unstable-v3 spec
// values). The platform backend owns the policy (when to enable,
// where the cursor rectangle goes, how pending events are applied
// on done); these constants are the shared wire facts.
//
// The manager hands out one text-input object per seat
// (get_text_input takes the seat, not a surface); enter/leave
// events then name the surface that has text-input focus. Client
// state (enable, surrounding text, cursor rectangle) is
// double-buffered: requests stage pending state and commit
// applies it atomically. Compositor events (preedit, commit,
// delete) are likewise pending until the done event whose serial
// equals the number of commit requests issued on the object.
package wayland

// Interface names.
ZWP_TEXT_INPUT_MANAGER_V3_INTERFACE :: "zwp_text_input_manager_v3"
ZWP_TEXT_INPUT_V3_INTERFACE :: "zwp_text_input_v3"

// zwp_text_input_manager_v3 requests.
ZWP_TEXT_INPUT_MANAGER_V3_REQUEST_DESTROY :: 0
ZWP_TEXT_INPUT_MANAGER_V3_REQUEST_GET_TEXT_INPUT :: 1

// zwp_text_input_v3 requests, in wire order. SET_AVAILABLE_ACTIONS
// and the input-panel requests exist since version 2; this
// backend binds version 1 and never sends them.
ZWP_TEXT_INPUT_V3_REQUEST_DESTROY :: 0
ZWP_TEXT_INPUT_V3_REQUEST_ENABLE :: 1
ZWP_TEXT_INPUT_V3_REQUEST_DISABLE :: 2
ZWP_TEXT_INPUT_V3_REQUEST_SET_SURROUNDING_TEXT :: 3
ZWP_TEXT_INPUT_V3_REQUEST_SET_TEXT_CHANGE_CAUSE :: 4
ZWP_TEXT_INPUT_V3_REQUEST_SET_CONTENT_TYPE :: 5
ZWP_TEXT_INPUT_V3_REQUEST_SET_CURSOR_RECTANGLE :: 6
ZWP_TEXT_INPUT_V3_REQUEST_COMMIT :: 7
ZWP_TEXT_INPUT_V3_REQUEST_SET_AVAILABLE_ACTIONS :: 8
ZWP_TEXT_INPUT_V3_REQUEST_SHOW_INPUT_PANEL :: 9
ZWP_TEXT_INPUT_V3_REQUEST_HIDE_INPUT_PANEL :: 10

// zwp_text_input_v3 events, in wire order. ACTION, LANGUAGE and
// PREEDIT_HINT exist since version 2 and are ignored here.
ZWP_TEXT_INPUT_V3_EVENT_ENTER :: 0
ZWP_TEXT_INPUT_V3_EVENT_LEAVE :: 1
ZWP_TEXT_INPUT_V3_EVENT_PREEDIT_STRING :: 2
ZWP_TEXT_INPUT_V3_EVENT_COMMIT_STRING :: 3
ZWP_TEXT_INPUT_V3_EVENT_DELETE_SURROUNDING_TEXT :: 4
ZWP_TEXT_INPUT_V3_EVENT_DONE :: 5
ZWP_TEXT_INPUT_V3_EVENT_ACTION :: 6
ZWP_TEXT_INPUT_V3_EVENT_LANGUAGE :: 7
ZWP_TEXT_INPUT_V3_EVENT_PREEDIT_HINT :: 8