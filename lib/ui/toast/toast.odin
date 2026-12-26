// Portable transient notification toasts for onaz:ui hosts.
//
// The caller owns the event loop and the clock: push() a toast
// whenever something happens, tick() it (or arm a one-shot
// timer from next_deadline_ms()) to expire it, forward pointer
// events to input() before the base UI so action/dismiss
// clicks are consumed, then draw() the stack last every frame
// while any toast is active. Message and action text are
// copied into fixed inline buffers on the Slot, so callers
// may pass stack-formatted (transient) strings safely; no
// allocation ever happens. No OS code, no foreign, no heap:
// dependencies are only onaz:gfx/canvas, onaz:ui types and
// onaz:ui/theme.
package toast

import "onaz:gfx/canvas"
import ui "onaz:ui"
import "onaz:ui/motion"

// MAX_TOASTS bounds the live stack; pushing past it evicts
// the oldest toast.
MAX_TOASTS :: 6

// DEFAULT_DURATION_MS is the auto-dismiss lifetime used when
// push() passes duration_ms == 0.
DEFAULT_DURATION_MS :: 3500

// MAX_MESSAGE and MAX_ACTION bound the copied inline text
// buffers on a Slot; longer strings are truncated on a UTF-8
// rune boundary.
MAX_MESSAGE :: 128
MAX_ACTION :: 32

// Every size here is in logical px (see State.scale).

// MAX_TOAST_WIDTH caps a toast card width (the canvas
// minus the edge margins caps it further on small canvases).
MAX_TOAST_WIDTH :: 320

EDGE_MARGIN :: 12 // px kept from the canvas edge (12px spec)
STACK_GAP :: 8 // px between stacked toasts
TOAST_PAD_X :: 11 // px inside the border, left and right
TOAST_PAD_Y :: 8 // px inside the border, above and below
TOAST_GAP :: 10 // px between message, action and dismiss
TOAST_LINE_H :: 18 // px; the least content height

// Kind selects the semantic tint of a toast.
Kind :: enum {
	Info,
	Success,
	Warning,
	Error,
}

// Corner selects the canvas corner the stack anchors to.
// Bottom_Right is the zero value, so a zero State stacks in
// the bottom-right corner as specified.
Corner :: enum {
	Bottom_Right,
	Bottom_Left,
	Top_Right,
	Top_Left,
}

// Item is a snapshot view of one live toast. message/action
// are string views into the Slot buffers inside State: they
// stay valid until that toast is dismissed, evicted, expired
// or the State is cleared/copied, and must not be retained
// beyond a mutation of the State.
Item :: struct {
	id:           u32,
	kind:         Kind,
	message:      string,
	action:       string,
	created_ms:   u64,
	duration_ms:  u32,
}

// Slot is one retained toast: the Item snapshot plus the
// fixed inline buffers its strings view into, and the hit
// rects stored by the last draw.
Slot :: struct {
	item:         Item,
	message_buf:  [MAX_MESSAGE]u8,
	action_buf:   [MAX_ACTION]u8,
	message_len:  int,
	action_len:   int,
	rect:         canvas.Rect,
	action_rect:  canvas.Rect,
	dismiss_rect: canvas.Rect,
	appear:       motion.Appear,
}

// State is the retained toast stack. The zero value is a
// valid empty stack anchored at Bottom_Right. corner may be
// set by the caller at any time; it takes effect on the next
// draw. Slots are kept compacted oldest-first. scale is the
// frame scale in permille (ui.scale_of; 0 = 1000), set like corner.
State :: struct {
	corner:       Corner,
	scale:        i32,
	slots:        [MAX_TOASTS]Slot,
	live:         int,
	next_id:      u32,
	geom_valid:   bool,
	ptr_x:        i32,
	ptr_y:        i32,
	ptr_valid:    bool,
	armed:        bool,
	arm_id:       u32,
	arm_dismiss:  bool,
}

effective_duration :: proc(duration_ms: u32) -> u32 {
	return duration_ms if duration_ms > 0 else DEFAULT_DURATION_MS
}

live_count :: proc(s: ^State) -> int {
	if s == nil {
		return 0
	}
	return min(max(s.live, 0), MAX_TOASTS)
}

// copy_trunc copies src into dst (no allocation) and returns
// the stored length, truncated on a UTF-8 rune boundary when
// src is longer than dst.
copy_trunc :: proc(dst: []u8, src: string) -> int {
	n := copy(dst, src)
	if n >= len(src) {
		return n
	}
	end := n
	for end > 0 && (src[end - 1] & 0xc0) == 0x80 {
		end -= 1
	}
	if end > 0 {
		b := src[end - 1]
		want := 0
		if b & 0x80 == 0 {
			want = 1
		} else if b & 0xe0 == 0xc0 {
			want = 2
		} else if b & 0xf0 == 0xe0 {
			want = 3
		} else if b & 0xf8 == 0xf0 {
			want = 4
		}
		if want == 0 || end - 1 + want > n {
			end -= 1
		}
	}
	return end
}

slot_sync :: proc(slot: ^Slot) {
	if slot == nil {
		return
	}
	slot.message_len = min(max(slot.message_len, 0), MAX_MESSAGE)
	slot.action_len = min(max(slot.action_len, 0), MAX_ACTION)
	slot.item.message = string(slot.message_buf[:slot.message_len])
	slot.item.action = string(slot.action_buf[:slot.action_len])
}

// invalidate drops stored hit rects and any armed press. It
// runs on every stack mutation, so input()/cursor_kind() only
// ever hit-test geometry from the most recent draw.
invalidate :: proc(s: ^State) {
	if s == nil {
		return
	}
	s.geom_valid = false
	s.armed = false
	s.arm_id = 0
	s.arm_dismiss = false
	for i in 0 ..< MAX_TOASTS {
		s.slots[i].rect = {}
		s.slots[i].action_rect = {}
		s.slots[i].dismiss_rect = {}
	}
}

find_index :: proc(s: ^State, id: u32) -> int {
	if s == nil || id == 0 {
		return -1
	}
	for i in 0 ..< live_count(s) {
		if s.slots[i].item.id == id {
			return i
		}
	}
	return -1
}

remove_at :: proc(s: ^State, idx: int) -> bool {
	if s == nil {
		return false
	}
	n := live_count(s)
	if idx < 0 || idx >= n {
		return false
	}
	for i := idx; i + 1 < n; i += 1 {
		s.slots[i] = s.slots[i + 1]
		slot_sync(&s.slots[i])
	}
	s.slots[n - 1] = Slot{}
	s.live = n - 1
	invalidate(s)
	return true
}

// push appends a toast of kind with message at now_ms and
// returns its unique non-zero id (0 only for a nil state).
// When the stack is full the oldest toast is evicted first.
// duration_ms == 0 uses DEFAULT_DURATION_MS. message/action
// are copied into the slot's fixed buffers (truncated at a
// rune boundary past MAX_MESSAGE/MAX_ACTION), so transient
// formatted strings are safe. An empty action paints no
// action button.
push :: proc(s: ^State, kind: Kind, message: string, now_ms: u64, duration_ms: u32 = 0, action: string = "") -> u32 {
	if s == nil {
		return 0
	}
	s.live = live_count(s)
	if s.live >= MAX_TOASTS {
		_ = remove_at(s, 0)
	}
	id := s.next_id
	if id == 0 {
		id = 1
	}
	s.next_id = id + 1
	slot := &s.slots[s.live]
	slot^ = Slot{}
	slot.item = Item{
		id = id,
		kind = kind,
		created_ms = now_ms,
		duration_ms = effective_duration(duration_ms),
	}
	slot.message_len = copy_trunc(slot.message_buf[:], message)
	slot.action_len = copy_trunc(slot.action_buf[:], action)
	slot_sync(slot)
	s.live += 1
	invalidate(s)
	return id
}

// dismiss removes the toast with id. It reports true only
// when a live toast was removed.
dismiss :: proc(s: ^State, id: u32) -> bool {
	if s == nil {
		return false
	}
	idx := find_index(s, id)
	if idx < 0 {
		return false
	}
	return remove_at(s, idx)
}

// clear empties the stack. corner, the id counter and the
// tracked pointer position are kept, so ids stay unique
// across a clear.
clear :: proc(s: ^State) {
	if s == nil {
		return
	}
	for i in 0 ..< MAX_TOASTS {
		s.slots[i] = Slot{}
	}
	s.live = 0
	invalidate(s)
}

// count reports the number of live toasts.
count :: proc(s: ^State) -> int {
	return live_count(s)
}

// item_at returns a snapshot view of the idx-th live toast
// (0 is the oldest), or false when out of range.
item_at :: proc(s: ^State, idx: int) -> (Item, bool) {
	if s == nil || idx < 0 || idx >= live_count(s) {
		return {}, false
	}
	return s.slots[idx].item, true
}

expired_at :: proc(slot: ^Slot, now_ms: u64) -> bool {
	if now_ms < slot.item.created_ms {
		return false // clock regression never expires
	}
	dur := u64(effective_duration(slot.item.duration_ms))
	return now_ms - slot.item.created_ms >= dur
}

// tick expires every toast whose now_ms - created_ms >= its
// duration. A clock reading earlier than a toast's creation
// (regression) never expires it. It reports true when at
// least one toast expired.
tick :: proc(s: ^State, now_ms: u64) -> (changed: bool) {
	if s == nil {
		return false
	}
	for i := live_count(s) - 1; i >= 0; i -= 1 {
		if expired_at(&s.slots[i], now_ms) {
			_ = remove_at(s, i)
			changed = true
		}
	}
	return changed
}

// next_deadline_ms reports the earliest expiry deadline
// across live toasts (created_ms + duration, saturating at
// max(u64)), so event-driven hosts can arm a one-shot timer
// with zero polling. armed is false when the stack is empty.
next_deadline_ms :: proc(s: ^State) -> (deadline_ms: u64, armed: bool) {
	if s == nil {
		return 0, false
	}
	for i in 0 ..< live_count(s) {
		slot := &s.slots[i]
		d := slot.item.created_ms + u64(effective_duration(slot.item.duration_ms))
		if d < slot.item.created_ms {
			d = max(u64)
		}
		if !armed || d < deadline_ms {
			deadline_ms = d
			armed = true
		}
	}
	return deadline_ms, armed
}

// Result is returned by input(). handled is true only for
// pointer events that hit a visible toast's action or dismiss
// button in the last drawn geometry. A matched primary
// down/up pair on the dismiss button removes the toast and
// sets dismissed_id; on the action button it removes the
// toast and sets action_id. Everything else — including
// clicks anywhere outside the buttons — is not handled and
// never blocks the base UI.
Result :: struct {
	handled:      bool,
	dismissed_id: u32,
	action_id:    u32,
}

point_in :: proc(r: canvas.Rect, x: i32, y: i32) -> bool {
	return r.w > 0 && r.h > 0 && x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h
}

button_at :: proc(s: ^State, x: i32, y: i32) -> (id: u32, is_dismiss: bool, hit: bool) {
	if s == nil || !s.geom_valid {
		return 0, false, false
	}
	for i in 0 ..< live_count(s) {
		slot := &s.slots[i]
		if point_in(slot.dismiss_rect, x, y) {
			return slot.item.id, true, true
		}
		if point_in(slot.action_rect, x, y) {
			return slot.item.id, false, true
		}
	}
	return 0, false, false
}

// input consumes one pointer event that hits a toast button
// and ignores everything else: Pointer_Move only tracks the
// pointer for cursor_kind(), a matched Pointer_Down/
// Pointer_Up pair on the same button activates (the down is
// handled, the up reports the id), and Cancel only clears
// the armed press and tracked pointer. Non-primary buttons
// never activate. Geometry comes from the last draw; a
// stack mutation invalidates it until the next draw.
input :: proc(s: ^State, ev: ui.Event) -> Result {
	if s == nil {
		return {}
	}
	#partial switch e in ev {
	case ui.Pointer_Move:
		s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
	case ui.Pointer_Down:
		s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
		if e.button != 1 {
			return {}
		}
		if id, is_dismiss, hit := button_at(s, e.x, e.y); hit {
			s.armed = true
			s.arm_id = id
			s.arm_dismiss = is_dismiss
			return Result{handled = true}
		}
		s.armed = false
		s.arm_id = 0
	case ui.Pointer_Up:
		if e.button != 1 {
			return {}
		}
		s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
		if !s.armed {
			return {}
		}
		arm_id, arm_dismiss := s.arm_id, s.arm_dismiss
		s.armed = false
		s.arm_id = 0
		s.arm_dismiss = false
		if id, is_dismiss, hit := button_at(s, e.x, e.y); hit && id == arm_id && is_dismiss == arm_dismiss {
			_ = dismiss(s, arm_id)
			res := Result{handled = true}
			if is_dismiss {
				res.dismissed_id = arm_id
			} else {
				res.action_id = arm_id
			}
			return res
		}
	case ui.Cancel:
		s.armed = false
		s.arm_id = 0
		s.arm_dismiss = false
		s.ptr_valid = false
	}
	return {}
}

// cursor_kind reports Pointer over an action/dismiss button
// at the last tracked pointer position, Default everywhere
// else (including not-yet-drawn or mutated stacks).
cursor_kind :: proc(s: ^State) -> ui.Cursor_Kind {
	if s == nil || !s.ptr_valid || !s.geom_valid {
		return .Default
	}
	_, _, hit := button_at(s, s.ptr_x, s.ptr_y)
	return .Pointer if hit else .Default
}