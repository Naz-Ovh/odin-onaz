#+build windows
// Lazy Windows compositor clock pacing: DirectComposition frame
// statistics on Windows 11 (22000+) with DWM timing fallback on
// Windows 10. Zero link-time Win11 dependency and zero idle cost
// (never touched while no window requests a frame).
package platform

import win "core:sys/windows"

COMPOSITION_FRAME_ID_COMPLETED :: u32(2)

// COMPOSITION_FRAME_STATS (dcomptypes.h): QPC ticks per frame.
COMPOSITION_FRAME_STATS :: struct {
	startTime:   u64,
	targetTime:  u64,
	framePeriod: u64,
}

// UNSIGNED_RATIO (dwmapi.h): fractional refresh/compose rate.
UNSIGNED_RATIO :: struct {
	uiNumerator:   u32,
	uiDenominator: u32,
}

// DWM_TIMING_INFO (dwmapi.h, pshpack1.h). cbSize must equal 292.
DWM_TIMING_INFO :: struct #packed {
	cbSize:                 u32,
	rateRefresh:            UNSIGNED_RATIO,
	qpcRefreshPeriod:       u64,
	rateCompose:            UNSIGNED_RATIO,
	qpcVBlank:              u64,
	cRefresh:               u64,
	cDXRefresh:             u32,
	qpcCompose:             u64,
	cFrame:                 u64,
	cDXPresent:             u32,
	cRefreshFrame:          u64,
	cFrameSubmitted:        u64,
	cDXPresentSubmitted:    u32,
	cFrameConfirmed:        u64,
	cDXPresentConfirmed:    u32,
	cRefreshConfirmed:      u64,
	cDXRefreshConfirmed:    u32,
	cFramesLate:            u64,
	cFramesOutstanding:     u32,
	cFrameDisplayed:        u64,
	qpcFrameDisplayed:      u64,
	cRefreshFrameDisplayed: u64,
	cFrameComplete:         u64,
	qpcFrameComplete:       u64,
	cFramePending:          u64,
	qpcFramePending:        u64,
	cFramesDisplayed:       u64,
	cFramesComplete:        u64,
	cFramesPending:         u64,
	cFramesAvailable:       u64,
	cFramesDropped:         u64,
	cFramesMissed:          u64,
	cRefreshNextDisplayed:  u64,
	cRefreshNextPresented:  u64,
	cRefreshesDisplayed:    u64,
	cRefreshesPresented:    u64,
	cRefreshStarted:        u64,
	cPixelsReceived:        u64,
	cPixelsDrawn:           u64,
	cBuffersEmpty:          u64,
}

#assert(size_of(DWM_TIMING_INFO) == 292)

Dcomp_Get_Frame_Id_Fn :: proc "system" (frameIdType: u32, frameId: ^u64) -> win.HRESULT
Dcomp_Get_Statistics_Fn :: proc "system" (
	frameId: u64,
	frameStats: ^COMPOSITION_FRAME_STATS,
	targetIdCount: win.UINT,
	targetIds: rawptr,
	actualTargetIdCount: ^win.UINT,
) -> win.HRESULT
Dcomp_Wait_Clock_Fn :: proc "system" (count: win.UINT, handles: ^win.HANDLE, timeoutInMs: win.DWORD) -> win.DWORD
Dwm_Get_Timing_Info_Fn :: proc "system" (hwnd: win.HWND, pTimingInfo: ^DWM_TIMING_INFO) -> win.HRESULT
Dwm_Flush_Fn :: proc "system" () -> win.HRESULT

// Compositor_Clock holds lazily loaded dcomp/dwmapi entry points
// and the latest compositor vblank estimate in monotonic ns.
Compositor_Clock :: struct {
	initialized:     bool,
	qpc_freq:        i64,
	dcomp_dll:       win.HMODULE,
	dwmapi_dll:      win.HMODULE,
	get_frame_id:    Dcomp_Get_Frame_Id_Fn,
	get_stats:       Dcomp_Get_Statistics_Fn,
	wait_clock:      Dcomp_Wait_Clock_Fn,
	dwm_get_timing:  Dwm_Get_Timing_Info_Fn,
	dwm_flush:       Dwm_Flush_Fn,
	comp_last_ns:    u64,
	comp_refresh_ns: u64,
	next_frame_ns:   u64,
}

// compositor_clock_init resolves QPC frequency and lazily loads
// dcomp.dll / dwmapi.dll once on the first frame request.
@(private)
compositor_clock_init :: proc "contextless" (c: ^Compositor_Clock) {
	if c.initialized {
		return
	}
	c.initialized = true
	freq: win.LARGE_INTEGER
	if win.QueryPerformanceFrequency(&freq) != false {
		c.qpc_freq = i64(freq)
	}
	dcomp_name := [10]u16{'d', 'c', 'o', 'm', 'p', '.', 'd', 'l', 'l', 0}
	if mod := win.LoadLibraryW(cast(win.LPCWSTR)&dcomp_name[0]); cast(rawptr)mod != nil {
		c.dcomp_dll = mod
		c.get_frame_id = cast(Dcomp_Get_Frame_Id_Fn)win.GetProcAddress(mod, "DCompositionGetFrameId")
		c.get_stats = cast(Dcomp_Get_Statistics_Fn)win.GetProcAddress(mod, "DCompositionGetStatistics")
		c.wait_clock = cast(Dcomp_Wait_Clock_Fn)win.GetProcAddress(mod, "DCompositionWaitForCompositorClock")
	}
	dwm_name := [11]u16{'d', 'w', 'm', 'a', 'p', 'i', '.', 'd', 'l', 'l', 0}
	if mod := win.LoadLibraryW(cast(win.LPCWSTR)&dwm_name[0]); cast(rawptr)mod != nil {
		c.dwmapi_dll = mod
		c.dwm_get_timing = cast(Dwm_Get_Timing_Info_Fn)win.GetProcAddress(mod, "DwmGetCompositionTimingInfo")
		c.dwm_flush = cast(Dwm_Flush_Fn)win.GetProcAddress(mod, "DwmFlush")
	}
}

@(private)
compositor_clock_destroy :: proc "contextless" (c: ^Compositor_Clock) {
	if cast(rawptr)c.dcomp_dll != nil {
		_ = win.FreeLibrary(c.dcomp_dll)
	}
	if cast(rawptr)c.dwmapi_dll != nil {
		_ = win.FreeLibrary(c.dwmapi_dll)
	}
	c^ = {}
}

@(private, require_results)
compositor_now_ns :: proc "contextless" (c: ^Compositor_Clock) -> u64 {
	if !c.initialized {
		compositor_clock_init(c)
	}
	if c.qpc_freq <= 0 {
		return u64(GetTickCount64()) * 1_000_000
	}
	counter: win.LARGE_INTEGER
	if win.QueryPerformanceCounter(&counter) == false {
		return u64(GetTickCount64()) * 1_000_000
	}
	return qpc_to_ns(i64(counter), c.qpc_freq)
}

// compositor_clock_refresh updates comp_last_ns and comp_refresh_ns
// from DirectComposition (Win11+) or DWM (Win10 fallback).
@(private)
compositor_clock_refresh :: proc "contextless" (c: ^Compositor_Clock) {
	if !c.initialized {
		compositor_clock_init(c)
	}
	if c.qpc_freq <= 0 {
		return
	}
	if c.get_frame_id != nil && c.get_stats != nil {
		frame_id: u64
		if c.get_frame_id(COMPOSITION_FRAME_ID_COMPLETED, &frame_id) >= 0 {
			stats: COMPOSITION_FRAME_STATS
			if c.get_stats(frame_id, &stats, 0, nil, nil) >= 0 {
				if stats.targetTime > 0 {
					c.comp_last_ns = qpc_to_ns(i64(stats.targetTime), c.qpc_freq)
				} else if stats.startTime > 0 {
					c.comp_last_ns = qpc_to_ns(i64(stats.startTime), c.qpc_freq)
				}
				if stats.framePeriod > 0 {
					c.comp_refresh_ns = qpc_to_ns(i64(stats.framePeriod), c.qpc_freq)
				}
				return
			}
		}
	}
	if c.dwm_get_timing != nil {
		info: DWM_TIMING_INFO
		info.cbSize = size_of(DWM_TIMING_INFO)
		if c.dwm_get_timing(nil, &info) >= 0 {
			if info.qpcVBlank > 0 {
				c.comp_last_ns = qpc_to_ns(i64(info.qpcVBlank), c.qpc_freq)
			}
			if info.qpcRefreshPeriod > 0 {
				c.comp_refresh_ns = qpc_to_ns(i64(info.qpcRefreshPeriod), c.qpc_freq)
			}
		}
	}
}

@(private, require_results)
any_frame_wanted :: proc "contextless" (b: ^Windows_Backend) -> bool {
	for i in 0 ..< WIN_MAX_WINDOWS {
		w := &b.windows[i]
		if w.occupied && w.frame_wanted && w.configured && !w.destroying {
			return true
		}
	}
	return false
}

// compositor_wait_timeout_ms caps base_wait_ms to the next
// compositor tick only while a window requests a frame. When no
// window has frame_wanted, base_wait_ms passes through untouched
// (zero idle wakeups).
@(private, require_results)
compositor_wait_timeout_ms :: proc "contextless" (b: ^Windows_Backend, base_wait_ms: win.DWORD) -> win.DWORD {
	if !any_frame_wanted(b) {
		return base_wait_ms
	}
	now_ns := compositor_now_ns(&b.comp_clock)
	if b.comp_clock.next_frame_ns <= now_ns {
		return 0
	}
	rem_ns := b.comp_clock.next_frame_ns - now_ns
	rem_ms := (rem_ns + 999_999) / 1_000_000
	if rem_ms == 0 {
		rem_ms = 1
	}
	cap_ms := win.DWORD(rem_ms) if rem_ms < u64(max(win.DWORD)) else max(win.DWORD) - 1
	if base_wait_ms == win.INFINITE || cap_ms < base_wait_ms {
		return cap_ms
	}
	return base_wait_ms
}
