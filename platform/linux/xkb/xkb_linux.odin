// Adapted from opaste (clipboard-manager/src/xkb/xkb_linux.odin); see README.md.
package xkb

import "core:c"
import "core:dynlib"
import "core:sys/linux"

// Dynamically resolved libxkbcommon entry points.
Api :: struct {
	__handle:                     dynlib.Library,
	xkb_context_new:              proc "c" (_: u32) -> rawptr,
	xkb_context_unref:            proc "c" (_: rawptr),
	xkb_keymap_new_from_buffer:   proc "c" (
		_: rawptr,
		_: rawptr,
		_: c.size_t,
		_: u32,
		_: u32,
	) -> rawptr,
	xkb_keymap_new_from_names:    proc "c" (_: rawptr, _: ^Rule_Names, _: u32) -> rawptr,
	xkb_keymap_unref:             proc "c" (_: rawptr),
	xkb_keymap_mod_get_index:     proc "c" (_: rawptr, _: cstring) -> u32,
	xkb_state_new:                proc "c" (_: rawptr) -> rawptr,
	xkb_state_unref:              proc "c" (_: rawptr),
	xkb_state_update_mask:        proc "c" (
		_: rawptr,
		_: u32,
		_: u32,
		_: u32,
		_: u32,
		_: u32,
		_: u32,
	) -> u32,
	xkb_state_key_get_one_sym:    proc "c" (_: rawptr, _: u32) -> u32,
	xkb_state_key_get_utf8:       proc "c" (_: rawptr, _: u32, _: rawptr, _: c.size_t) -> c.int,
	xkb_state_mod_name_is_active: proc "c" (_: rawptr, _: cstring, _: u32) -> c.int,
	xkb_keysym_to_utf32:          proc "c" (_: u32) -> u32,
	xkb_keysym_get_name:          proc "c" (_: u32, _: rawptr, _: c.size_t) -> c.int,
}
// Names used to compile a keymap from installed layout data.
Rule_Names :: struct {
	rules, model, layout, variant, options: cstring,
}
// Errors produced by keyboard initialization and keymap compilation.
Xkb_Error :: enum u8 {
	None,
	Library_Missing,
	Symbol_Missing,
	Context_Failed,
	Keymap_Failed,
}
// A keyboard error or a Linux system error.
Error :: union #shared_nil {
	Xkb_Error,
	linux.Errno,
}
// Modifiers exposed to the popup.
Modifier :: enum u8 {
	Ctrl,
	Shift,
	Alt,
	Super,
}
// Active popup modifiers.
Modifiers :: bit_set[Modifier;u8]
// Owns the library, context, keymap, and state while loaded.
Keyboard :: struct {
	api:                Api,
	ctx, keymap, state: rawptr,
	loaded:             bool,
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

// Loads the library and creates a context.
@(require_results)
load :: proc(k: ^Keyboard) -> Error {
	if k.loaded {
		return nil
	}
	count, _ := dynlib.initialize_symbols(&k.api, "libxkbcommon.so.0")
	if count < 0 {
		return Xkb_Error.Library_Missing
	}
	if count != 14 ||
	   k.api.xkb_context_new == nil ||
	   k.api.xkb_context_unref == nil ||
	   k.api.xkb_keymap_new_from_buffer == nil ||
	   k.api.xkb_keymap_new_from_names == nil ||
	   k.api.xkb_keymap_unref == nil ||
	   k.api.xkb_keymap_mod_get_index == nil ||
	   k.api.xkb_state_new == nil ||
	   k.api.xkb_state_unref == nil ||
	   k.api.xkb_state_update_mask == nil ||
	   k.api.xkb_state_key_get_one_sym == nil ||
	   k.api.xkb_state_key_get_utf8 == nil ||
	   k.api.xkb_state_mod_name_is_active == nil ||
	   k.api.xkb_keysym_to_utf32 == nil ||
	   k.api.xkb_keysym_get_name == nil {
		_ = dynlib.unload_library(k.api.__handle)
		k^ = {}
		return Xkb_Error.Symbol_Missing
	}
	k.ctx = k.api.xkb_context_new(0)
	if k.ctx == nil {
		_ = dynlib.unload_library(k.api.__handle)
		k^ = {}
		return Xkb_Error.Context_Failed
	}
	k.loaded = true
	return nil
}
// Installs a compiled keymap only after creating its state.
@(private, require_results)
install_keymap :: proc(k: ^Keyboard, keymap: rawptr) -> Error {
	if keymap == nil {
		return Xkb_Error.Keymap_Failed
	}
	state := k.api.xkb_state_new(keymap)
	if state == nil {
		k.api.xkb_keymap_unref(keymap)
		return Xkb_Error.Keymap_Failed
	}
	if k.state != nil {
		k.api.xkb_state_unref(k.state)
	}
	if k.keymap != nil {
		k.api.xkb_keymap_unref(k.keymap)
	}
	k.keymap = keymap
	k.state = state
	return nil
}
// Consumes a keymap descriptor and installs its text keymap.
@(require_results)
set_keymap_fd :: proc(k: ^Keyboard, fd: linux.Fd, size: u32) -> Error {
	defer _ = linux.close(fd)
	if !k.loaded || size == 0 {
		return Xkb_Error.Keymap_Failed
	}
	data, err := linux.mmap(0, uint(size), {.READ}, {.PRIVATE}, fd, 0)
	if err != nil {
		return err
	}
	defer _ = linux.munmap(data, uint(size))
	keymap := k.api.xkb_keymap_new_from_buffer(k.ctx, data, c.size_t(size - 1), 1, 0)
	return install_keymap(k, keymap)
}
// Compiles and installs a named keyboard layout.
@(require_results)
set_keymap_names :: proc(k: ^Keyboard, layout: cstring) -> Error {
	if !k.loaded {
		return Xkb_Error.Keymap_Failed
	}
	names := Rule_Names {
		layout = layout,
	}
	return install_keymap(k, k.api.xkb_keymap_new_from_names(k.ctx, &names, 0))
}
// Applies compositor modifier and layout masks.
update_mods :: proc(k: ^Keyboard, depressed, latched, locked, group: u32) {
	if k.loaded && k.state != nil {
		_ = k.api.xkb_state_update_mask(k.state, depressed, latched, locked, 0, 0, group)
	}
}
// Returns the keysym and buffer-backed UTF-8 for a Wayland keycode.
key :: proc(k: ^Keyboard, wl_keycode: u32, buf: []byte) -> (sym: u32, text: string) {
	if !k.loaded || k.state == nil {
		return 0, ""
	}
	code := wl_keycode + 8
	sym = k.api.xkb_state_key_get_one_sym(k.state, code)
	n := k.api.xkb_state_key_get_utf8(k.state, code, raw_data(buf), c.size_t(len(buf)))
	if n >= 0 && int(n) < len(buf) {
		text = string(buf[:int(n)])
	}
	return
}
// Returns the effective popup modifiers.
modifiers :: proc(k: ^Keyboard) -> Modifiers {
	result: Modifiers
	if !k.loaded || k.state == nil {
		return result
	}
	if k.api.xkb_state_mod_name_is_active(k.state, "Control", 8) > 0 {
		result += {.Ctrl}
	}
	if k.api.xkb_state_mod_name_is_active(k.state, "Shift", 8) > 0 {
		result += {.Shift}
	}
	if k.api.xkb_state_mod_name_is_active(k.state, "Mod1", 8) > 0 {
		result += {.Alt}
	}
	if k.api.xkb_state_mod_name_is_active(k.state, "Mod4", 8) > 0 {
		result += {.Super}
	}
	return result
}
// Converts a keysym to its Unicode code point.
keysym_rune :: proc(k: ^Keyboard, sym: u32) -> rune {
	if !k.loaded {
		return 0
	}
	return rune(k.api.xkb_keysym_to_utf32(sym))
}
// Returns the mask for a named keymap modifier.
mod_mask :: proc(k: ^Keyboard, name: cstring) -> u32 {
	if !k.loaded || k.keymap == nil {
		return 0
	}
	index := k.api.xkb_keymap_mod_get_index(k.keymap, name)
	if index >= 32 {
		return 0
	}
	return u32(1) << index
}
// Releases all owned XKB resources and resets the keyboard.
unload :: proc(k: ^Keyboard) {
	if k.loaded {
		if k.state != nil {
			k.api.xkb_state_unref(k.state)
		}
		if k.keymap != nil {
			k.api.xkb_keymap_unref(k.keymap)
		}
		if k.ctx != nil {
			k.api.xkb_context_unref(k.ctx)
		}
		_ = dynlib.unload_library(k.api.__handle)
	}
	k^ = {}
}

// Returns the keysym name backed by the supplied buffer.
keysym_name :: proc(k: ^Keyboard, sym: u32, buf: []byte) -> string {
	if !k.loaded {
		return ""
	}
	n := k.api.xkb_keysym_get_name(sym, raw_data(buf), c.size_t(len(buf)))
	if n < 0 || int(n) >= len(buf) {
		return ""
	}
	return string(buf[:int(n)])
}
