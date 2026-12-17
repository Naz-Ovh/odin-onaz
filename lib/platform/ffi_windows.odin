#+build windows
// Win32 bindings missing from core:sys/windows (checked
// /usr/local/Odin/core/sys/windows): MsgWaitForMultipleObjectsEx
// and GetMessageTime (user32), GetTickCount64 (kernel32),
// DwmExtendFrameIntoClientArea (dwmapi; the stdlib dwmapi.odin
// declares it but dragdrop_windows.odin is the only user, so the
// binding lives here with the other missing procs), and the
// IMM32 composition procs below (ImmGetContext,
// ImmReleaseContext, ImmGetCompositionStringW,
// ImmSetCompositionWindow, ImmSetCandidateWindow). Kept in
// this one foreign block so everything else uses the stdlib
// bindings. Signatures are the Win32 ABI shapes (imm.h).
package platform

import win "core:sys/windows"

foreign import onaz_user32 "system:User32.lib"
foreign import onaz_kernel32 "system:Kernel32.lib"
foreign import onaz_imm32 "system:Imm32.lib"
foreign import onaz_dwmapi "system:Dwmapi.lib"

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

// DwmExtendFrameIntoClientArea (dwmapi.h): extends the DWM frame
// into the client area by the MARGINS amounts (win.MARGINS from
// ux_theme.odin). A 1px margin on every side keeps the drop
// shadow and resize border of a frameless (WM_NCCALCSIZE) custom
// titlebar window while the client covers the window rect
// (W5; see dragdrop_windows.odin). HRESULT success is >= 0.
@(default_calling_convention = "system")
foreign onaz_dwmapi {
	DwmExtendFrameIntoClientArea :: proc(hWnd: win.HWND, pMarInset: ^win.MARGINS) -> win.HRESULT ---
}

// IMM32 (imm.h) shapes core:sys/windows lacks. HIMC is the
// input context handle; rawptr keeps this file free of a
// distinct handle type the stdlib does not define.
HIMC :: rawptr

// GCS_* composition-string flags (imm.h).
GCS_COMPREADSTR :: win.DWORD(0x0001)
GCS_COMPATTR    :: win.DWORD(0x0002)
GCS_COMPCLAUSE  :: win.DWORD(0x0004)
GCS_COMPSTR     :: win.DWORD(0x0008)
GCS_CURSORPOS   :: win.DWORD(0x0100)
GCS_DELTASTART  :: win.DWORD(0x0200)
GCS_RESULTREADSTR :: win.DWORD(0x0200)
GCS_RESULTSTR   :: win.DWORD(0x0800)
GCS_RESULTCLAUSE :: win.DWORD(0x1000)

// CFS_* composition/candidate form styles (imm.h).
CFS_POINT           :: win.DWORD(0x0002)
CFS_FORCE_POSITION  :: win.DWORD(0x0020)
CFS_CANDIDATEPOS    :: win.DWORD(0x0040)
CFS_EXCLUDE         :: win.DWORD(0x0080)

// COMPOSITIONFORM (imm.h): dwStyle plus a POINT position and
// a RECT area, both in client coordinates of the window.
COMPOSITIONFORM :: struct {
	dwStyle: win.DWORD,
	ptCurrentPos: win.POINT,
	rcArea: win.RECT,
}

// CANDIDATEFORM (imm.h): adds the candidate-list index.
CANDIDATEFORM :: struct {
	dwIndex: win.DWORD,
	dwStyle: win.DWORD,
	ptCurrentPos: win.POINT,
	rcArea: win.RECT,
}

@(default_calling_convention = "system")
foreign onaz_imm32 {
	ImmGetContext :: proc(hWnd: win.HWND) -> HIMC ---
	ImmReleaseContext :: proc(hWnd: win.HWND, hIMC: HIMC) -> win.BOOL ---
	ImmGetCompositionStringW :: proc(hIMC: HIMC, dwIndex: win.DWORD, lpBuf: win.LPVOID, dwBufLen: win.DWORD) -> win.DWORD ---
	ImmSetCompositionWindow :: proc(hIMC: HIMC, lpCompForm: ^COMPOSITIONFORM) -> win.BOOL ---
	ImmSetCandidateWindow :: proc(hIMC: HIMC, lpCandidate: ^CANDIDATEFORM) -> win.BOOL ---
}
