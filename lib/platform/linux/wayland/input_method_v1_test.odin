// Checks input-method-v1 wire facts against the protocol XML.
#+private
package wayland

import "core:testing"

// Asserts interface names and opcodes returned from the XML recount.
@(test)
test_input_method_v1_opcodes :: proc(t: ^testing.T) {
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_INTERFACE, "zwp_input_method_context_v1")
	testing.expect_value(t, ZWP_INPUT_METHOD_V1_INTERFACE, "zwp_input_method_v1")
	testing.expect_value(t, ZWP_INPUT_PANEL_V1_INTERFACE, "zwp_input_panel_v1")
	testing.expect_value(t, ZWP_INPUT_PANEL_SURFACE_V1_INTERFACE, "zwp_input_panel_surface_v1")

	// destroy is the first request, so every later opcode shifts by one.
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_REQUEST_DESTROY, 0)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_REQUEST_COMMIT_STRING, 1)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_REQUEST_PREEDIT_STRING, 2)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_REQUEST_PREEDIT_STYLING, 3)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_REQUEST_PREEDIT_CURSOR, 4)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_REQUEST_DELETE_SURROUNDING_TEXT, 5)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_REQUEST_CURSOR_POSITION, 6)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_REQUEST_MODIFIERS_MAP, 7)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_REQUEST_KEYSYM, 8)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_REQUEST_GRAB_KEYBOARD, 9)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_REQUEST_KEY, 10)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_REQUEST_MODIFIERS, 11)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_REQUEST_LANGUAGE, 12)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_REQUEST_TEXT_DIRECTION, 13)

	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_EVENT_SURROUNDING_TEXT, 0)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_EVENT_RESET, 1)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_EVENT_CONTENT_TYPE, 2)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_EVENT_INVOKE_ACTION, 3)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_EVENT_COMMIT_STATE, 4)
	testing.expect_value(t, ZWP_INPUT_METHOD_CONTEXT_V1_EVENT_PREFERRED_LANGUAGE, 5)

	testing.expect_value(t, ZWP_INPUT_METHOD_V1_EVENT_ACTIVATE, 0)
	testing.expect_value(t, ZWP_INPUT_METHOD_V1_EVENT_DEACTIVATE, 1)

	testing.expect_value(t, ZWP_INPUT_PANEL_V1_REQUEST_GET_INPUT_PANEL_SURFACE, 0)
	testing.expect_value(t, ZWP_INPUT_PANEL_SURFACE_V1_REQUEST_SET_TOPLEVEL, 0)
	testing.expect_value(t, ZWP_INPUT_PANEL_SURFACE_V1_REQUEST_SET_OVERLAY_PANEL, 1)
	testing.expect_value(t, INPUT_PANEL_SURFACE_V1_POSITION_CENTER_BOTTOM, 0)
}
