#+build windows
// Win32 bindings missing from core:sys/windows (checked
// /usr/local/Odin/core/sys/windows): MsgWaitForMultipleObjectsEx
// and GetMessageTime (user32), GetTickCount64 (kernel32). Kept in
// this one foreign block so everything else uses the stdlib
// bindings. Signatures are the Win32 ABI shapes.
package platform

import win "core:sys/windows"

foreign import onaz_user32 "system:User32.lib"
foreign import onaz_kernel32 "system:Kernel32.lib"

// MWMO_INPUTAVAILABLE: MsgWait returns as soon as input is
// available instead of waiting for a peekable message.
MWMO_INPUTAVAILABLE :: win.DWORD(0x0000_0004)

@(default_calling_convention = "system")
foreign onaz_user32 {
	MsgWaitForMultipleObjectsEx :: proc(nCount: win.DWORD, pHandles: [^]win.HANDLE, dwMilliseconds: win.DWORD, dwWakeMask: win.DWORD, dwFlags: win.DWORD) -> win.DWORD ---
	GetMessageTime :: proc() -> win.DWORD ---
}

@(default_calling_convention = "system")
foreign onaz_kernel32 {
	GetTickCount64 :: proc() -> win.ULONGLONG ---
}
