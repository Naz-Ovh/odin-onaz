# onaz:platform/linux/xkb

Thin `libxkbcommon` wrapper loaded lazily with `core:dynlib`: keymap
from a Wayland fd or layout names, keysym + UTF-8 text per keycode, and
modifier state. Adapted from opaste (`clipboard-manager/src/xkb/`).

Import as `import "onaz:platform/linux/xkb"` with `-collection:onaz=packages`.
Linux only: `xkb_stub.odin` returns `Xkb_Error.Unsupported` elsewhere.

## API

- `Keyboard` (zero value valid): `load`, `unload`,
  `set_keymap_fd(k, fd, size)`, `set_keymap_names(k, layout)`,
  `update_mods(k, depressed, latched, locked, group)`.
- `key(k, wl_keycode, buf) -> (sym, text)`, `modifiers(k)`,
  `keysym_rune`, `keysym_name`, `mod_mask`.
- `KEY_*` constants for the common keysyms callers map to actions.