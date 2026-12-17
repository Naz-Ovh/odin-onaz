# onaz:platform/linux/xkb

Thin `libxkbcommon` wrapper loaded lazily with `core:dynlib`: keymap
from a Wayland fd or layout names, keysym + UTF-8 text per keycode,
modifier and lock state, layout groups, and compose (dead keys /
multi-key sequences). Adapted from opaste (`clipboard-manager/src/xkb/`).

Import as `import "onaz:platform/linux/xkb"` with `-collection:onaz=packages`.
Linux only: `xkb_stub.odin` returns `Xkb_Error.Unsupported` elsewhere.

## API

- `Keyboard` (zero value valid): `load`, `unload`,
  `set_keymap_fd(k, fd, size)`, `set_keymap_names(k, layout)`,
  `update_mods(k, depressed, latched, locked, group)`.
- `key(k, wl_keycode, buf) -> (sym, text)`, `modifiers(k)`
  (Control/Shift/Mod1-or-Alt/Mod4-or-Super resolved by
  `xkb_keymap_mod_get_index` at keymap install), `locks(k) ->
  Locks{caps, num}`, `keysym_rune`, `keysym_name`,
  `mod_index`/`mod_mask` by name.
- `xkb_compose_linux.odin`: `set_compose_locale(k, locale)`
  (nil/"" = LC_ALL, then LC_CTYPE, then LANG via `compose_locale`),
  `set_compose_from_buffer(k, table, locale)`,
  `compose_feed(k, sym, buf) -> (Compose_Status, sym, text)`,
  `reset_compose`. `load` installs the locale table best-effort,
  so dead keys work without extra calls; `key` then returns the
  composed keysym/text (pending dead key: original sym, no text).
- Layout groups: `num_layouts`, `layout_group` (effective),
  `layout_name`, `layout_index`, `set_layout_group` (preserves
  the last `update_mods` masks), and `key_repeats` per keycode.
- `KEY_*` constants for the common keysyms callers map to actions.
