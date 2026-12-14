# onaz:pack/setup_ui

Reusable, customizable graphical installer wizard built purely on
`onaz:ui`, `onaz:ui/theme`, `onaz:gfx/canvas`, and `onaz:app` (zero OS
APIs, cross-compiles cleanly to Linux, Windows, and macOS).

Two usage modes:
1. **Preset window (`run_window`)**: configure `Wizard_Config`, initial
   `Wizard_State`, and `Setup_Callbacks` to launch a ready-made themed
   setup window with zero idle CPU usage.
2. **Custom host (`wizard_build` + `wizard_commit`)**: call
   `wizard_build` inside your own `ui` frame loop and commit staged
   user edits + page navigation with `wizard_commit` after
   `ui.frame_end` commits.
