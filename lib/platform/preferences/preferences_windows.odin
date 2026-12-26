// Windows: SystemParametersInfoW gives the value. A registry notification
// on the key that stores it signals an event in the platform's waits.
package preferences

import win "core:sys/windows"
import "onaz:platform"

foreign import advapi32 "system:Advapi32.lib"

@(default_calling_convention = "system")
foreign advapi32 {
	RegNotifyChangeKeyValue :: proc(key: win.HKEY, subtree: win.BOOL, filter: win.DWORD, event: win.HANDLE, asynchronous: win.BOOL) -> win.LSTATUS ---
}

// Backend holds the watched registry key and the event it signals.
Backend :: struct {
	key:     win.HKEY,
	event:   win.HANDLE,
	wait_id: platform.External_Wait_Id,
}

// start reads the value and arms the notification; UI thread only.
@(require_results)
start :: proc(w: ^Watcher, p: ^platform.Platform, allocator := context.allocator) -> Error {
	if w == nil || p == nil {
		return .Bad_Input
	}
	if w.backend.wait_id != 0 {
		return .None
	}
	w.platform = p
	w.allocator = allocator
	read_value(w)
	w.backend.event = win.CreateEventW(nil, false, false, nil)
	if w.backend.event == nil {
		return .Os_Failed
	}
	opened := win.RegOpenKeyExW(win.HKEY_CURRENT_USER, win.L("Control Panel\\Desktop"), 0, win.KEY_NOTIFY, &w.backend.key)
	if opened != 0 || !arm(w) {
		release(w)
		return .Unavailable
	}
	id, werr := platform.external_wait_register(p, platform.External_Handle(uintptr(w.backend.event)), 0)
	if werr != nil {
		release(w)
		full := werr == platform.Error(platform.Platform_Error.Limit_Reached)
		return .Limit_Reached if full else .Os_Failed
	}
	w.backend.wait_id = id
	return .None
}

// handle re-arms, then re-reads, when ev is the watcher's own.
handle :: proc(w: ^Watcher, ev: platform.External_Ready) -> (mine: bool, changed: bool) {
	if w == nil || w.backend.wait_id == 0 || ev.id != w.backend.wait_id {
		return false, false
	}
	before := w.value
	// A failed re-arm only ends change reports; the event resets itself.
	_ = arm(w)
	read_value(w)
	return true, w.value != before
}

// stop unregisters and closes; call it before the platform is destroyed.
stop :: proc(w: ^Watcher) {
	if w == nil {
		return
	}
	if w.backend.wait_id != 0 {
		_ = platform.external_wait_unregister(w.platform, w.backend.wait_id)
	}
	release(w)
	w^ = {}
}

@(private = "file")
release :: proc(w: ^Watcher) {
	if w.backend.key != nil {
		_ = win.RegCloseKey(w.backend.key)
		w.backend.key = nil
	}
	if w.backend.event != nil {
		_ = win.CloseHandle(w.backend.event)
		w.backend.event = nil
	}
}

@(private = "file")
arm :: proc(w: ^Watcher) -> bool {
	REG_NOTIFY_CHANGE_LAST_SET :: 0x0000_0004
	return RegNotifyChangeKeyValue(w.backend.key, false, REG_NOTIFY_CHANGE_LAST_SET, w.backend.event, true) == 0
}

@(private = "file")
read_value :: proc(w: ^Watcher) {
	animations: win.BOOL = true
	if win.SystemParametersInfoW(win.SPI_GETCLIENTAREAANIMATION, 0, &animations, 0) {
		w.value.reduced_motion = !bool(animations)
	}
}
