// Compose tables (dead keys and multi-key sequences) and layout
// group reporting/switching. Lazily dlopen'd entry points are
// declared in xkb_linux.odin (Api); this file owns the semantics.
package xkb

import "core:c"
import "core:os"
import "core:strings"

// Result of feeding a keysym to the compose state.
Compose_Status :: enum u8 {
	None,
	Nothing,
	Composing,
	Composed,
	Cancelled,
}

// Returns the first non-empty of LC_ALL, LC_CTYPE, LANG.
@(private)
locale_first :: proc(lc_all, lc_ctype, lang: string) -> string {
	if len(lc_all) > 0 {
		return lc_all
	}
	if len(lc_ctype) > 0 {
		return lc_ctype
	}
	return lang
}
// Returns the compose locale from LC_ALL, LC_CTYPE, then LANG.
compose_locale :: proc(allocator := context.temp_allocator) -> string {
	lc_all, _ := os.lookup_env("LC_ALL", allocator)
	if len(lc_all) > 0 {
		return lc_all
	}
	lc_ctype, _ := os.lookup_env("LC_CTYPE", allocator)
	if len(lc_ctype) > 0 {
		return lc_ctype
	}
	lang, _ := os.lookup_env("LANG", allocator)
	return lang
}
// Installs a newly built compose table/state, releasing the old pair
// and the previous owned locale string after a successful build.
@(private, require_results)
compose_install :: proc(k: ^Keyboard, table: rawptr, locale_owned: string) -> Error {
	if table == nil {
		if len(locale_owned) > 0 {
			delete(locale_owned, k.alloc)
		}
		return Xkb_Error.Compose_Failed
	}
	state := k.api.xkb_compose_state_new(table)
	if state == nil {
		k.api.xkb_compose_table_unref(table)
		if len(locale_owned) > 0 {
			delete(locale_owned, k.alloc)
		}
		return Xkb_Error.Compose_Failed
	}
	if k.compose_state != nil {
		k.api.xkb_compose_state_unref(k.compose_state)
	}
	if k.compose_table != nil {
		k.api.xkb_compose_table_unref(k.compose_table)
	}
	if len(k.compose_locale_str) > 0 {
		delete(k.compose_locale_str, k.alloc)
	}
	k.compose_table = table
	k.compose_state = state
	k.compose_locale_str = locale_owned
	return nil
}
// Builds a compose table from an in-memory table text (for tests and
// embedded tables). locale may be nil; it only labels the table.
@(require_results)
set_compose_from_buffer :: proc(k: ^Keyboard, buffer: string, locale: cstring) -> Error {
	if !k.loaded || k.ctx == nil {
		return Xkb_Error.Compose_Failed
	}
	table := k.api.xkb_compose_table_new_from_buffer(
		k.ctx, raw_data(buffer), c.size_t(len(buffer)), locale, COMPOSE_FORMAT_TEXT, 0)
	return compose_install(k, table, "")
}
// Loads the system compose table for locale (nil or "" selects the
// LC_ALL/LC_CTYPE/LANG environment locale). The locale string is
// retained by the keyboard until the next compose install or unload.
@(require_results)
set_compose_locale :: proc(k: ^Keyboard, locale: cstring) -> Error {
	if !k.loaded || k.ctx == nil {
		return Xkb_Error.Compose_Failed
	}
	owned: string
	loc := locale
	if loc == nil || loc == "" {
		owned = compose_locale(k.alloc)
		if len(owned) == 0 {
			loc = nil
		} else {
			loc = cstring(raw_data(owned))
		}
	} else {
		cloned, cerr := strings.clone(string(loc), k.alloc)
		if cerr != nil {
			return Xkb_Error.Compose_Failed
		}
		owned = cloned
	}
	table := k.api.xkb_compose_table_new_from_locale(k.ctx, loc, 0)
	return compose_install(k, table, owned)
}
// Resets any in-progress compose sequence.
reset_compose :: proc(k: ^Keyboard) {
	if k.loaded && k.compose_state != nil {
		k.api.xkb_compose_state_reset(k.compose_state)
	}
}
// Feeds one keysym to the compose state. buf is written only on
// .Composed. On .Nothing/.Cancelled/.None the keysym was not
// consumed as a composition and out_sym is the input keysym; on
// .Composing out_sym is also the input (dead) keysym with no text.
compose_feed :: proc(k: ^Keyboard, sym: u32, buf: []byte) -> (status: Compose_Status, out_sym: u32, text: string) {
	if !k.loaded || k.compose_state == nil || sym == 0 {
		return .None, sym, ""
	}
	if k.api.xkb_compose_state_feed(k.compose_state, sym) == 0 {
		return .None, sym, ""
	}
	switch k.api.xkb_compose_state_get_status(k.compose_state) {
	case 1:
		return .Composing, sym, ""
	case 2:
		out_sym = k.api.xkb_compose_state_get_one_sym(k.compose_state)
		if len(buf) > 0 {
			n := k.api.xkb_compose_state_get_utf8(k.compose_state, raw_data(buf), c.size_t(len(buf)))
			if n >= 0 && int(n) < len(buf) {
				text = string(buf[:int(n)])
			}
		}
		return .Composed, out_sym, text
	case 3:
		k.api.xkb_compose_state_reset(k.compose_state)
		return .Cancelled, sym, ""
	case:
		return .Nothing, sym, ""
	}
}
// Returns whether the key at wl_keycode repeats when held.
key_repeats :: proc(k: ^Keyboard, wl_keycode: u32) -> bool {
	if !k.loaded || k.keymap == nil {
		return false
	}
	return k.api.xkb_keymap_key_repeats(k.keymap, wl_keycode + 8) > 0
}
// Returns the number of layout groups in the active keymap.
num_layouts :: proc(k: ^Keyboard) -> u32 {
	if !k.loaded || k.keymap == nil {
		return 0
	}
	return k.api.xkb_keymap_num_layouts(k.keymap)
}
// Returns the effective layout group of the keyboard state.
layout_group :: proc(k: ^Keyboard) -> u32 {
	if !k.loaded || k.state == nil {
		return 0
	}
	return k.api.xkb_state_serialize_layout(k.state, COMP_LAYOUT_EFFECTIVE)
}
// Copies the name of layout group into buf; "" when unknown/too long.
layout_name :: proc(k: ^Keyboard, group: u32, buf: []byte) -> string {
	if !k.loaded || k.keymap == nil {
		return ""
	}
	name := k.api.xkb_keymap_layout_get_name(k.keymap, group)
	if name == nil {
		return ""
	}
	s := string(name)
	if len(s) >= len(buf) {
		return ""
	}
	copy(buf, transmute([]byte)s)
	return string(buf[:len(s)])
}
// Returns the group index of a named layout, or LAYOUT_INVALID.
layout_index :: proc(k: ^Keyboard, name: cstring) -> u32 {
	if !k.loaded || k.keymap == nil {
		return LAYOUT_INVALID
	}
	return k.api.xkb_keymap_layout_get_index(k.keymap, name)
}
// Switches the effective layout group, preserving the modifier
// masks last passed to update_mods. The group is the locked layout.
@(require_results)
set_layout_group :: proc(k: ^Keyboard, group: u32) -> Error {
	if !k.loaded || k.keymap == nil || k.state == nil {
		return Xkb_Error.Keymap_Failed
	}
	if group >= num_layouts(k) {
		return Xkb_Error.Bad_Layout
	}
	_ = k.api.xkb_state_update_mask(k.state, k.last_dep, k.last_lat, k.last_lock, 0, 0, group)
	return nil
}
