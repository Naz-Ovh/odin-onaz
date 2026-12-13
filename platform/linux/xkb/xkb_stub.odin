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
