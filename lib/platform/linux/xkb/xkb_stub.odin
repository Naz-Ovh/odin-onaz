#+build !linux
package xkb

// Errors produced by keyboard initialization.
Xkb_Error :: enum u8 {
	None,
	Library_Missing,
	Symbol_Missing,
	Context_Failed,
	Keymap_Failed,
	Unsupported,
	Compose_Failed,
	Bad_Layout,
}
// A keyboard error.
Error :: union #shared_nil {
	Xkb_Error,
}
// Modifiers exposed to callers.
Modifier :: enum u8 {
	Ctrl,
	Shift,
	Alt,
	Super,
}
// Active modifiers.
Modifiers :: bit_set[Modifier; u8]
// Caps-lock and Num-lock state.
Locks :: struct {
	caps, num: bool,
}
// Result of feeding a keysym to the compose state.
Compose_Status :: enum u8 {
	None,
	Nothing,
	Composing,
	Composed,
	Cancelled,
}
// Invalid modifier or layout index.
MOD_INDEX_INVALID :: 0xffff_ffff
LAYOUT_INVALID :: 0xffff_ffff
// Keyboard is the unsupported-platform stub.
Keyboard :: struct {
	loaded: bool,
}

KEY_LEFT :: 0xff51
KEY_RIGHT :: 0xff53
KEY_TAB :: 0xff09
KEY_ISO_LEFT_TAB :: 0xfe20
KEY_UP :: 0xff52
KEY_DOWN :: 0xff54
KEY_PAGE_UP :: 0xff55
KEY_PAGE_DOWN :: 0xff56
KEY_HOME :: 0xff50
KEY_END :: 0xff57
KEY_RETURN :: 0xff0d
KEY_KP_ENTER :: 0xff8d
KEY_ESCAPE :: 0xff1b
KEY_BACKSPACE :: 0xff08
KEY_DELETE :: 0xffff

// load always fails on this platform.
@(require_results)
load :: proc(k: ^Keyboard) -> Error {
	k^ = {}
	return Xkb_Error.Unsupported
}

// unload resets the stub keyboard.
unload :: proc(k: ^Keyboard) {
	k^ = {}
}

// set_keymap_fd always fails on this platform.
@(require_results)
set_keymap_fd :: proc(k: ^Keyboard, fd: i32, size: u32) -> Error {
	_ = k
	_ = fd
	_ = size
	return Xkb_Error.Unsupported
}

// set_keymap_names always fails on this platform.
@(require_results)
set_keymap_names :: proc(k: ^Keyboard, layout: cstring) -> Error {
	_ = k
	_ = layout
	return Xkb_Error.Unsupported
}

// update_mods is a no-op on this platform.
update_mods :: proc(k: ^Keyboard, depressed, latched, locked, group: u32) {
	_ = k
	_ = depressed
	_ = latched
	_ = locked
	_ = group
}

// key returns no keysym on this platform.
key :: proc(k: ^Keyboard, wl_keycode: u32, buf: []byte) -> (sym: u32, text: string) {
	_ = k
	_ = wl_keycode
	_ = buf
	return
}

// modifiers returns no modifiers on this platform.
modifiers :: proc(k: ^Keyboard) -> Modifiers {
	_ = k
	return {}
}

// keysym_rune returns no rune on this platform.
keysym_rune :: proc(k: ^Keyboard, sym: u32) -> rune {
	_ = k
	_ = sym
	return 0
}

// mod_mask returns an invalid index on this platform.
mod_mask :: proc(k: ^Keyboard, name: cstring) -> u32 {
	_ = k
	_ = name
	return 32
}

// keysym_name returns nothing on this platform.
keysym_name :: proc(k: ^Keyboard, sym: u32, buf: []byte) -> string {
	_ = k
	_ = sym
	_ = buf
	return ""
}

// locks returns no locks on this platform.
locks :: proc(k: ^Keyboard) -> Locks {
	_ = k
	return {}
}

// mod_index returns an invalid index on this platform.
mod_index :: proc(k: ^Keyboard, name: cstring) -> u32 {
	_ = k
	_ = name
	return MOD_INDEX_INVALID
}

// set_compose_from_buffer always fails on this platform.
@(require_results)
set_compose_from_buffer :: proc(k: ^Keyboard, buffer: string, locale: cstring) -> Error {
	_ = k
	_ = buffer
	_ = locale
	return Xkb_Error.Unsupported
}

// set_compose_locale always fails on this platform.
@(require_results)
set_compose_locale :: proc(k: ^Keyboard, locale: cstring) -> Error {
	_ = k
	_ = locale
	return Xkb_Error.Unsupported
}

// reset_compose is a no-op on this platform.
reset_compose :: proc(k: ^Keyboard) {
	_ = k
}

// compose_feed never composes on this platform.
compose_feed :: proc(k: ^Keyboard, sym: u32, buf: []byte) -> (status: Compose_Status, out_sym: u32, text: string) {
	_ = k
	_ = buf
	return .None, sym, ""
}

// key_repeats is false on this platform.
key_repeats :: proc(k: ^Keyboard, wl_keycode: u32) -> bool {
	_ = k
	_ = wl_keycode
	return false
}

// num_layouts is zero on this platform.
num_layouts :: proc(k: ^Keyboard) -> u32 {
	_ = k
	return 0
}

// layout_group is zero on this platform.
layout_group :: proc(k: ^Keyboard) -> u32 {
	_ = k
	return 0
}

// layout_name returns nothing on this platform.
layout_name :: proc(k: ^Keyboard, group: u32, buf: []byte) -> string {
	_ = k
	_ = group
	_ = buf
	return ""
}

// layout_index returns an invalid index on this platform.
layout_index :: proc(k: ^Keyboard, name: cstring) -> u32 {
	_ = k
	_ = name
	return LAYOUT_INVALID
}

// set_layout_group always fails on this platform.
@(require_results)
set_layout_group :: proc(k: ^Keyboard, group: u32) -> Error {
	_ = k
	_ = group
	return Xkb_Error.Unsupported
}

// compose_locale is empty on this platform.
compose_locale :: proc(allocator := context.temp_allocator) -> string {
	_ = allocator
	return ""
}

