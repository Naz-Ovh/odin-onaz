#+build linux
// Adapted from opaste (clipboard-manager/src/xkb/xkb_linux_test.odin); see README.md.
#+private
package xkb

import "core:sys/linux"
import "core:testing"
import "core:unicode/utf8"

// Checks zero-initialized and repeatedly unloaded keyboards.
@(test)
test_zero :: proc(t: ^testing.T) {
	k: Keyboard
	unload(&k)
	unload(&k)
	buf: [16]byte
	sym, text := key(&k, 30, buf[:])
	testing.expect_value(t, sym, 0)
	testing.expect_value(t, text, "")
	testing.expect_value(t, keysym_rune(&k, 0x61), 0)
}
// Checks US key translation, modifier handling, and unloading.
@(test)
test_us :: proc(t: ^testing.T) {
	k: Keyboard
	if !testing.expect(t, load(&k) == nil) {
		return
	}
	defer unload(&k)
	if !testing.expect(t, set_keymap_names(&k, "us") == nil) {
		return
	}
	buf: [32]byte
	sym, text := key(&k, 30, buf[:])
	testing.expect_value(t, sym, 0x61)
	testing.expect_value(t, text, "a")
	testing.expect_value(t, keysym_rune(&k, 0x61), 'a')
	shift := mod_mask(&k, "Shift")
	testing.expect(t, shift != 0)
	update_mods(&k, shift, 0, 0, 0)
	_, text = key(&k, 30, buf[:])
	testing.expect_value(t, text, "A")
	testing.expect(t, .Shift in modifiers(&k))
	sym, _ = key(&k, 28, buf[:])
	testing.expect_value(t, sym, KEY_RETURN)
	sym, _ = key(&k, 14, buf[:])
	testing.expect_value(t, sym, KEY_BACKSPACE)
	unload(&k)
	testing.expect(
		t,
		!k.loaded && k.ctx == nil && k.keymap == nil && k.state == nil && k.api.__handle == nil,
	)
}
// Checks that the Bengali layout produces a single Bengali rune.
@(test)
test_bengali :: proc(t: ^testing.T) {
	k: Keyboard
	if !testing.expect(t, load(&k) == nil) {
		return
	}
	defer unload(&k)
	if !testing.expect(t, set_keymap_names(&k, "bd") == nil) {
		return
	}
	buf: [32]byte
	_, text := key(&k, 30, buf[:])
	r, width := utf8.decode_rune_in_string(text)
	testing.expect(t, r >= 0x0980 && r <= 0x09ff && width == len(text))
}
// Checks that a rejected descriptor is closed and preserves the keymap.
@(test)
test_keymap_fd_failure :: proc(t: ^testing.T) {
	k: Keyboard
	if !testing.expect(t, load(&k) == nil) {
		return
	}
	defer unload(&k)
	if !testing.expect(t, set_keymap_names(&k, "us") == nil) {
		return
	}
	fd, err := linux.memfd_create("xkb-test", {})
	if !testing.expect(t, err == nil) {
		return
	}
	result := set_keymap_fd(&k, fd, 0)
	testing.expect(t, result == Error(Xkb_Error.Keymap_Failed))
	_, read_err := linux.read(fd, nil)
	testing.expect(t, read_err == .EBADF)
	buf: [32]byte
	_, text := key(&k, 30, buf[:])
	testing.expect_value(t, text, "a")
}
