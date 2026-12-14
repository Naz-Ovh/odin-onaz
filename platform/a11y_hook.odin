#+build windows
// Accessibility hook contract (M3 R3): the window backends
// expose "this window has an accessibility provider" without
// knowing anything about ui. The screen-reader bridges
// themselves live in onaz:platform/a11y (which imports both
// onaz:platform and onaz:ui); platform only carries the
// hook. This keeps the layering platform < a11y < ui-side
// hosts: platform never imports ui (not even transitively),
// so consumers that also use a legacy package named `ui`
// (FDM's microui) cannot hit a duplicate-package clash.
//
// The hook is two words per window: an opaque provider
// pointer (the a11y package's bridge, cast through rawptr)
// and one WM_GETOBJECT callback (Windows only). Rules:
//   - The callback is set at attach time by the a11y
//     package (windows: a11y.attach_windows); there is no
//     backend-selection table — the window proc calls the
//     one callback if present, else DefWindowProc.
//   - The callback returns (handled, lresult): handled
//     false means "not mine, use DefWindowProc".
//   - Linux needs no hook (AT-SPI is a separate bus client
//     the a11y package drives directly).
//   - macOS: the NSView stores the opaque pointer in its
//     indexed ivar (Darwin_View_State.a11y); the a11y
//     package's IMPs read it back through the accessor
//     below. No callback is needed there because AppKit
//     asks the view directly.
package platform

import "base:runtime"

// A11y_Hook is the per-window accessibility attachment
// (windows backend: see window_windows.odin).
// Zero value = no provider (the common case: zero cost,
// the wndproc never branches on it beyond a nil test).
A11y_Hook :: struct {
	provider: rawptr,
	// getobject answers WM_GETOBJECT for the window
	// (Windows). Parameters are the message HWND +
	// wParam/lParam widened to i64 so this contract stays
	// OS-neutral; the a11y package narrows them back.
	// Returns (handled, lresult-as-i64). Nil = no provider.
	getobject: proc "contextless" (provider: rawptr, hwnd, w_param, l_param: i64) -> (bool, i64),
}

// window_a11y_hook returns the hook pointer for a window
// slot (windows backend; nil/invalid yields nil).
@(private, require_results)
window_a11y_hook :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window) -> ^A11y_Hook {
	if b == nil || w == nil {
		return nil
	}
	return &w.a11y_hook
}

// window_set_a11y_hook binds (or clears, with a zero hook)
// the accessibility provider for one open window. Called
// by the a11y package at attach time; the hook's provider
// pointer is opaque to platform (never dereferenced here).
@(require_results)
window_set_a11y_hook :: proc(p: ^Platform, h: Window_Handle, hook: A11y_Hook) -> Error {
	context = runtime.default_context()
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	b.windows[idx].a11y_hook = hook
	return nil
}

// a11y_getobject_dispatch is the wndproc WM_GETOBJECT entry:
// if the window carries a hook with a callback, call it and
// return its LRESULT; otherwise report unhandled so the
// caller falls back to DefWindowProcW. Contextless (the
// callback restores its own context, like every COM entry).
@(private, require_results)
a11y_getobject_dispatch :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window, hwnd, w_param, l_param: i64) -> (bool, i64) {
	hook := window_a11y_hook(b, w)
	if hook == nil || hook.getobject == nil || hook.provider == nil {
		return false, 0
	}
	return hook.getobject(hook.provider, hwnd, w_param, l_param)
}
