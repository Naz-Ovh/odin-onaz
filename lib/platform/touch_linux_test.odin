#+build linux

package platform

import "core:testing"
import "onaz:platform/linux/wayland"

// Touch -> pointer mapping (A7): primary point down/motion/up,
// secondary points ignored, cancel finalizes as a release. The
// fake window is not resizable and has no drag rect, so the
// custom-titlebar gesture checks pass through to button events.
@(test)
test_touch_primary_point_mapping :: proc(t: ^testing.T) {
	b: Linux_Backend
	fake_backend_focus(&b)
	h := fake_window(&b, 0, 20)
	b.touch = 77
	w := &b.windows[0]
	testing.expect(t, w.resizable == false, "fake window not resizable")

	down :: proc(m: ^wayland.Message, serial, time_ms: u32, id: i32, x, y: i32) {
		wayland.message_begin(m, 77, wayland.WL_TOUCH_EVENT_DOWN)
		wayland.put_uint(m, serial)
		wayland.put_uint(m, time_ms)
		wayland.put_object(m, 20)
		wayland.put_int(m, id)
		wayland.put_int(m, x)
		wayland.put_int(m, y)
	}
	motion :: proc(m: ^wayland.Message, time_ms: u32, id: i32, x, y: i32) {
		wayland.message_begin(m, 77, wayland.WL_TOUCH_EVENT_MOTION)
		wayland.put_uint(m, time_ms)
		wayland.put_int(m, id)
		wayland.put_int(m, x)
		wayland.put_int(m, y)
	}
	up :: proc(m: ^wayland.Message, serial, time_ms: u32, id: i32) {
		wayland.message_begin(m, 77, wayland.WL_TOUCH_EVENT_UP)
		wayland.put_uint(m, serial)
		wayland.put_uint(m, time_ms)
		wayland.put_int(m, id)
	}

	m: wayland.Message
	down(&m, 50, 100, 3, 2560, 5120)
	ev := make_event(&m, 77, wayland.WL_TOUCH_EVENT_DOWN)
	testing.expect(t, touch_event(&b, &ev), "primary down handled")
	testing.expect(t, b.touch_active && b.touch_id == 3 && b.touch_window == 0, "primary touch recorded")
	ev1, ok1 := queue_pop(&b)
	mv, is_mv := ev1.(Pointer_Move)
	testing.expect(t, ok1 && is_mv && mv.window == h && mv.x == 10 && mv.y == 20 && .Left in mv.buttons, "down queues move with Left held")
	ev2, ok2 := queue_pop(&b)
	btn, is_btn := ev2.(Pointer_Button)
	testing.expect(t, ok2 && is_btn && btn.window == h && btn.button == .Left && btn.pressed && btn.serial == Button_Serial(50) && btn.x == 10 && btn.y == 20 && btn.time_ms == 100, "down queues pressed Left with serial")

	motion(&m, 110, 3, 3072, 5120)
	evm := make_event(&m, 77, wayland.WL_TOUCH_EVENT_MOTION)
	testing.expect(t, touch_event(&b, &evm), "primary motion handled")
	ev3, ok3 := queue_pop(&b)
	mv3, is_mv3 := ev3.(Pointer_Move)
	testing.expect(t, ok3 && is_mv3 && mv3.window == h && mv3.x == 12 && mv3.y == 20 && .Left in mv3.buttons, "motion queues move with Left held")

	// Secondary point: down/motion/up all ignored.
	down(&m, 51, 111, 4, 9999, 9999)
	e82 := make_event(&m, 77, wayland.WL_TOUCH_EVENT_DOWN)
	testing.expect(t, touch_event(&b, &e82), "secondary down handled")
	motion(&m, 112, 4, 8888, 8888)
	e4m := make_event(&m, 77, wayland.WL_TOUCH_EVENT_MOTION)
	testing.expect(t, touch_event(&b, &e4m), "secondary motion handled")
	up(&m, 52, 113, 4)
	e4u := make_event(&m, 77, wayland.WL_TOUCH_EVENT_UP)
	testing.expect(t, touch_event(&b, &e4u), "secondary up handled")
	_, sec := queue_pop(&b)
	testing.expect(t, !sec, "secondary point emits nothing")
	testing.expect(t, b.touch_active && b.touch_id == 3, "primary survives secondary")

	// Frame is a no-op.
	wayland.message_begin(&m, 77, wayland.WL_TOUCH_EVENT_FRAME)
	evf := make_event(&m, 77, wayland.WL_TOUCH_EVENT_FRAME)
	testing.expect(t, touch_event(&b, &evf), "frame handled")
	_, fr := queue_pop(&b)
	testing.expect(t, !fr, "frame emits nothing")

	up(&m, 53, 120, 3)
	evu := make_event(&m, 77, wayland.WL_TOUCH_EVENT_UP)
	testing.expect(t, touch_event(&b, &evu), "primary up handled")
	ev4, ok4 := queue_pop(&b)
	btn4, is_btn4 := ev4.(Pointer_Button)
	testing.expect(t, ok4 && is_btn4 && btn4.window == h && btn4.button == .Left && !btn4.pressed && btn4.serial == Button_Serial(53), "up queues released Left")
	testing.expect(t, !b.touch_active, "touch cleared on up")

	// Cancel finalizes an active point as a release carrying
	// the down serial.
	down(&m, 60, 200, 3, 2560, 2560)
	evd2 := make_event(&m, 77, wayland.WL_TOUCH_EVENT_DOWN)
	testing.expect(t, touch_event(&b, &evd2), "second down handled")
	_, _ = queue_pop(&b)
	_, _ = queue_pop(&b)
	wayland.message_begin(&m, 77, wayland.WL_TOUCH_EVENT_CANCEL)
	evc := make_event(&m, 77, wayland.WL_TOUCH_EVENT_CANCEL)
	testing.expect(t, touch_event(&b, &evc), "cancel handled")
	ev5, ok5 := queue_pop(&b)
	btn5, is_btn5 := ev5.(Pointer_Button)
	testing.expect(t, ok5 && is_btn5 && btn5.window == h && btn5.button == .Left && !btn5.pressed && btn5.serial == Button_Serial(60), "cancel queues released Left with down serial")
	testing.expect(t, !b.touch_active, "touch cleared on cancel")

	// Motion for the cancelled id afterwards is ignored.
	motion(&m, 210, 3, 2560, 2560)
	evm2 := make_event(&m, 77, wayland.WL_TOUCH_EVENT_MOTION)
	testing.expect(t, touch_event(&b, &evm2), "stale motion handled")
	_, stale := queue_pop(&b)
	testing.expect(t, !stale, "stale motion emits nothing")
}

// Pointer gestures: swipe updates map to precise wheel events,
// pinch updates are parsed and ignored.
@(test)
test_pointer_gesture_swipe_to_wheel :: proc(t: ^testing.T) {
	b: Linux_Backend
	fake_backend_focus(&b)
	h := fake_window(&b, 0, 20)
	b.gesture_swipe = 88
	b.gesture_pinch = 89
	b.windows[0].pointer_x = 12
	b.windows[0].pointer_y = 20

	m: wayland.Message
	wayland.message_begin(&m, 88, wayland.ZWP_POINTER_GESTURE_SWIPE_V1_EVENT_BEGIN)
	wayland.put_uint(&m, 1)
	wayland.put_uint(&m, 200)
	wayland.put_object(&m, 20)
	wayland.put_uint(&m, 2)
	evb := make_event(&m, 88, wayland.ZWP_POINTER_GESTURE_SWIPE_V1_EVENT_BEGIN)
	testing.expect(t, gesture_event(&b, &evb), "swipe begin handled")
	testing.expect(t, b.swipe_active && b.swipe_window == 0, "swipe bound to window")

	wayland.message_begin(&m, 88, wayland.ZWP_POINTER_GESTURE_SWIPE_V1_EVENT_UPDATE)
	wayland.put_uint(&m, 210)
	wayland.put_int(&m, -2560)
	wayland.put_int(&m, 1280)
	evu := make_event(&m, 88, wayland.ZWP_POINTER_GESTURE_SWIPE_V1_EVENT_UPDATE)
	testing.expect(t, gesture_event(&b, &evu), "swipe update handled")
	ev1, ok1 := queue_pop(&b)
	wh, is_wh := ev1.(Pointer_Wheel)
	testing.expect(t, ok1 && is_wh && wh.window == h && wh.dx == -10 && wh.dy == 5 && wh.precise && wh.time_ms == 210, "swipe maps to precise wheel")

	wayland.message_begin(&m, 89, wayland.ZWP_POINTER_GESTURE_PINCH_V1_EVENT_BEGIN)
	wayland.put_uint(&m, 2)
	wayland.put_uint(&m, 220)
	wayland.put_object(&m, 20)
	wayland.put_uint(&m, 2)
	evpb := make_event(&m, 89, wayland.ZWP_POINTER_GESTURE_PINCH_V1_EVENT_BEGIN)
	testing.expect(t, gesture_event(&b, &evpb), "pinch begin handled")

	wayland.message_begin(&m, 89, wayland.ZWP_POINTER_GESTURE_PINCH_V1_EVENT_UPDATE)
	wayland.put_uint(&m, 230)
	wayland.put_int(&m, 256)
	wayland.put_int(&m, -256)
	wayland.put_int(&m, 307)
	wayland.put_int(&m, 128)
	evpu := make_event(&m, 89, wayland.ZWP_POINTER_GESTURE_PINCH_V1_EVENT_UPDATE)
	testing.expect(t, gesture_event(&b, &evpu), "pinch update handled")
	_, pinch_ev := queue_pop(&b)
	testing.expect(t, !pinch_ev, "pinch emits nothing")

	wayland.message_begin(&m, 88, wayland.ZWP_POINTER_GESTURE_SWIPE_V1_EVENT_END)
	wayland.put_uint(&m, 3)
	wayland.put_uint(&m, 240)
	wayland.put_int(&m, 0)
	eve := make_event(&m, 88, wayland.ZWP_POINTER_GESTURE_SWIPE_V1_EVENT_END)
	testing.expect(t, gesture_event(&b, &eve), "swipe end handled")
	testing.expect(t, !b.swipe_active, "swipe cleared on end")

	wayland.message_begin(&m, 88, wayland.ZWP_POINTER_GESTURE_SWIPE_V1_EVENT_UPDATE)
	wayland.put_uint(&m, 250)
	wayland.put_int(&m, 256)
	wayland.put_int(&m, 256)
	evu2 := make_event(&m, 88, wayland.ZWP_POINTER_GESTURE_SWIPE_V1_EVENT_UPDATE)
	testing.expect(t, gesture_event(&b, &evu2), "post-end swipe update handled")
	_, stale := queue_pop(&b)
	testing.expect(t, !stale, "post-end swipe emits nothing")
}