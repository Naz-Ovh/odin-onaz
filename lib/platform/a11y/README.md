# onaz:platform/a11y — screen-reader bridges (M3)

Bridges the `onaz:ui` accessibility snapshot to the OS screen
reader on each platform: Windows UI Automation, Linux
AT-SPI2, macOS NSAccessibility. This package imports both
`onaz:platform` and `onaz:ui`; `onaz:platform` itself never
imports `onaz:ui` (layering: platform < a11y < hosts — see
`../a11y_hook.odin` for the window contract).

Build with `-collection:onaz=<onaz root>` and
`import "onaz:platform/a11y"`.

## Lifecycle

```odin
br: a11y.A11y_Bridge
a11y.a11y_bridge_attach(&br, {ctx = &ui_ctx}) // portable core
a11y.attach_windows(plat, handle, &br)         // windows (rules below)
// or a11y.a11y_bridge_attach_linux(&br) / a11y.attach_darwin(plat, handle, &br)
// per committed frame:
a11y.a11y_bridge_flush_windows(&br, hwnd)      // or a11y_bridge_flush_linux / a11y_bridge_flush_darwin
// per wait batch (linux/darwin):
a11y.a11y_bridge_poll_linux(&br)               // or a11y_bridge_poll_darwin(view, &br)
a11y.a11y_bridge_detach(&br)                   // (+ a11y_bridge_detach_linux(&br) on linux)
```

Zero cost until the OS asks: the ui snapshot is enabled
lazily on first WM_GETOBJECT (UIA), the org.a11y.Status
`IsEnabled` watch (AT-SPI), or the `isAccessibilityEnabled`
poll (macOS). Enabling allocates the snapshot pools once
(512 nodes / 512 changes / 128 overrides ≈ 96 KiB) and
re-inits the ui context once (ui has no runtime toggle).

## Files

- `a11y_core.odin` — portable bridge core: lazy pools,
  snapshot tree walking, change classification.
- `a11y_uia_map.odin` + `a11y_uia_layout.odin` — UIA
  role/pattern/property mapping and COM layout types
  (portable, pinned by tests on every OS).
- `a11y_windows*.odin` — UIA provider (Simple/Fragment/
  Root + 13 pattern interfaces, hand-built vtables),
  VARIANT/SAFEARRAY plumbing, WM_GETOBJECT hook glue.
- `a11y_atspi_map.odin`, `a11y_linux*.odin` — AT-SPI2
  server over the accessibility bus (Accessible/Component/
  Action/Value/Text/Selection, Event.Object `siiva{sv}`).
- `a11y_ns_map.odin`, `a11y_darwin.odin` — NSAccessibility
  IMPs on the platform NSView subclass.

Windows attach note: `attach_windows` registers the
`WM_GETOBJECT` hook (`plat.A11y_Hook`) — the platform
wndproc calls it with (hwnd, wparam, lparam); no HWND
getter is needed. macOS: `attach_darwin` stores the opaque
provider in the view's indexed ivar and installs the
accessibility IMPs on the view class. Linux needs no
window hook (separate bus client; `a11y_bridge_attach_linux` opens
the session bus and watches Status).

## Tests

Headless mapping/layout tests run on every OS
(`odin test platform/a11y`). The live AT-SPI test is
opt-in: `odin test platform/a11y -define:A11Y_LIVE_TESTS=true`
(registers on the real accessibility bus, introspects,
invokes; skips cleanly without one). Windows owner
runbook (Narrator + Accessibility Insights/Inspect) lives
in `../README.md` (R3: compile + layout pins only, not yet
exercised against a real UIA client).
