# onaz:pack/setup_ui

Reusable, customizable two-column graphical installer wizard (`680x460`)
built purely on `onaz:ui`, `onaz:ui/theme`, `onaz:gfx/canvas`, and
`onaz:ui/app` (zero OS APIs, cross-compiles cleanly to Linux, Windows, and
macOS). Uses custom window chrome with a full draggable titlebar, left
branding/step-tracker sidebar, animated gradient progress bar, and light/dark
theme support.

Two usage modes:
1. **Preset window (`run_window`)**: configure `Wizard_Config`, initial
   `Wizard_State`, and `Setup_Callbacks` to launch a ready-made themed
   setup window with custom draggable titlebar and zero idle CPU usage.
2. **Custom host (`wizard_build` + `wizard_commit`)**: call
   `wizard_build` inside your own `ui` frame loop (primitives write `Wizard_State`) and commit staged
   page navigation and actions with `wizard_commit` after
   `ui.frame_end` commits (plus `titlebar_drag_rect` and `stamp_window_chrome`
   when `state.custom_titlebar` is enabled).

## Interactive Demo

From `packages/onaz`:

```sh
just setup-demo
just setup-demo --dark
just setup-demo --installed
just setup-demo --fail
```
