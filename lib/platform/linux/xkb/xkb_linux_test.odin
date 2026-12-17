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
	low, err := linux.memfd_create("xkb-test", {})
	if !testing.expect(t, err == nil) {
		return
	}
	// Move to a high number: parallel tests reuse the lowest free
	// descriptor, which could make the EBADF check below see a new fd.
	fd, derr := linux.dup2(low, linux.Fd(900))
	linux.close(low)
	if !testing.expect(t, derr == nil) {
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

// Dead-acute keysym (xkbcommon dead keys) and a minimal test table.
DEAD_ACUTE :: 0xfe51
TEST_COMPOSE :: "<dead_acute> <e> : \"é\" eacute\n<Multi_key> <e> <e> : \"ee\"\n"

// Checks locale precedence LC_ALL > LC_CTYPE > LANG.
@(test)
test_compose_locale_order :: proc(t: ^testing.T) {
	testing.expect_value(t, locale_first("fr_FR", "de_DE", "en_US"), "fr_FR")
	testing.expect_value(t, locale_first("", "de_DE", "en_US"), "de_DE")
	testing.expect_value(t, locale_first("", "", "en_GB"), "en_GB")
	testing.expect_value(t, locale_first("", "", ""), "")
}

// Checks dead_acute + e composes to é from a buffer table,
// cancellation, and the key() integration on the de layout.
@(test)
test_compose_dead_acute :: proc(t: ^testing.T) {
	k: Keyboard
	if !testing.expect(t, load(&k) == nil) {
		return
	}
	defer unload(&k)
	if !testing.expect(t, set_keymap_names(&k, "de") == nil) {
		return
	}
	if !testing.expect(t, set_compose_from_buffer(&k, TEST_COMPOSE, "en_US.UTF-8") == nil) {
		return
	}
	buf: [32]byte
	status, _, _ := compose_feed(&k, DEAD_ACUTE, buf[:])
	testing.expect_value(t, status, Compose_Status.Composing)
	composed, sym, text := compose_feed(&k, 0x65, buf[:])
	testing.expect_value(t, composed, Compose_Status.Composed)
	testing.expect_value(t, sym, 0xe9)
	testing.expect_value(t, text, "é")
	// Cancelled sequence reports Cancelled and resets.
	status, _, _ = compose_feed(&k, DEAD_ACUTE, buf[:])
	testing.expect_value(t, status, Compose_Status.Composing)
	status, _, _ = compose_feed(&k, 0x7a, buf[:])
	testing.expect_value(t, status, Compose_Status.Cancelled)
	status, _, _ = compose_feed(&k, 0x65, buf[:])
	testing.expect_value(t, status, Compose_Status.Nothing)
	// key() integration: wl 13 is dead_acute on de, wl 18 is e.
	sym, text = key(&k, 13, buf[:])
	testing.expect_value(t, sym, DEAD_ACUTE)
	testing.expect_value(t, text, "")
	sym, text = key(&k, 18, buf[:])
	testing.expect_value(t, sym, 0xe9)
	testing.expect_value(t, text, "é")
}

// Checks layout group reporting, switching, and bad-group rejection.
@(test)
test_layout_switch :: proc(t: ^testing.T) {
	k: Keyboard
	if !testing.expect(t, load(&k) == nil) {
		return
	}
	defer unload(&k)
	if !testing.expect(t, set_keymap_names(&k, "us,de") == nil) {
		return
	}
	testing.expect_value(t, num_layouts(&k), u32(2))
	testing.expect_value(t, layout_group(&k), u32(0))
	name_buf: [64]byte
	testing.expect_value(t, layout_name(&k, 1, name_buf[:]), "German")
	testing.expect_value(t, layout_index(&k, "German"), u32(1))
	testing.expect_value(t, layout_index(&k, "NoSuchLayout"), LAYOUT_INVALID)
	buf: [32]byte
	// wl 21 is the Y key: y on us, z on de.
	sym, _ := key(&k, 21, buf[:])
	testing.expect_value(t, sym, 0x79)
	if !testing.expect(t, set_layout_group(&k, 1) == nil) {
		return
	}
	testing.expect_value(t, layout_group(&k), u32(1))
	sym, _ = key(&k, 21, buf[:])
	testing.expect_value(t, sym, 0x7a)
	testing.expect_value(t, set_layout_group(&k, 7), Error(Xkb_Error.Bad_Layout))
	testing.expect_value(t, layout_group(&k), u32(1))
	if !testing.expect(t, set_layout_group(&k, 0) == nil) {
		return
	}
	sym, _ = key(&k, 21, buf[:])
	testing.expect_value(t, sym, 0x79)
}

// Checks modifier lookup by name (Mod1/Mod4/Lock/Mod2) and locks.
@(test)
test_mod_lookup_and_locks :: proc(t: ^testing.T) {
	k: Keyboard
	if !testing.expect(t, load(&k) == nil) {
		return
	}
	defer unload(&k)
	if !testing.expect(t, set_keymap_names(&k, "us") == nil) {
		return
	}
	shift_idx := mod_index(&k, "Shift")
	testing.expect(t, shift_idx != MOD_INDEX_INVALID)
	testing.expect_value(t, mod_mask(&k, "Shift"), u32(1) << shift_idx)
	testing.expect_value(t, mod_index(&k, "NoSuchModifier"), MOD_INDEX_INVALID)
	testing.expect_value(t, mod_mask(&k, "NoSuchModifier"), u32(0))
	update_mods(&k, mod_mask(&k, "Mod1"), 0, 0, 0)
	testing.expect(t, .Alt in modifiers(&k), "Mod1 reports Alt")
	update_mods(&k, mod_mask(&k, "Mod4"), 0, 0, 0)
	testing.expect(t, .Super in modifiers(&k), "Mod4 reports Super")
	update_mods(&k, 0, 0, 0, 0)
	locked := mod_mask(&k, "Lock") | mod_mask(&k, "Mod2")
	update_mods(&k, 0, 0, locked, 0)
	state := locks(&k)
	testing.expect(t, state.caps && state.num, "Caps and Num locked")
	update_mods(&k, 0, 0, 0, 0)
	state = locks(&k)
	testing.expect(t, !state.caps && !state.num, "locks clear")
}

// Checks per-key repeat reporting.
@(test)
test_key_repeats :: proc(t: ^testing.T) {
	k: Keyboard
	if !testing.expect(t, load(&k) == nil) {
		return
	}
	defer unload(&k)
	if !testing.expect(t, set_keymap_names(&k, "us") == nil) {
		return
	}
	testing.expect(t, key_repeats(&k, 30), "a repeats")
	testing.expect(t, !key_repeats(&k, 42), "left shift does not repeat")
}

// Checks the new procs are safe on a zero keyboard.
@(test)
test_zero_compose_layout :: proc(t: ^testing.T) {
	k: Keyboard
	buf: [16]byte
	status, sym, text := compose_feed(&k, 0x65, buf[:])
	testing.expect_value(t, status, Compose_Status.None)
	testing.expect_value(t, sym, 0x65)
	testing.expect_value(t, text, "")
	testing.expect_value(t, num_layouts(&k), u32(0))
	testing.expect_value(t, layout_group(&k), u32(0))
	testing.expect_value(t, layout_name(&k, 0, buf[:]), "")
	testing.expect_value(t, layout_index(&k, "us"), LAYOUT_INVALID)
	testing.expect(t, !key_repeats(&k, 30))
	state := locks(&k)
	testing.expect(t, !state.caps && !state.num)
	unload(&k)
}

