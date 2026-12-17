package platform

import "base:intrinsics"

import CF "core:sys/darwin/CoreFoundation"
import NS "core:sys/darwin/Foundation"
import AppKit "vendor:darwin/AppKit"
import posix "core:sys/posix"
import cffi "core:c"

// App bootstrap for the macOS backend: the shared
// NSApplication (+ its autorelease pool), the view
// subclass registration guard, and the wake pipe joined
// to the run loop through a CFSocket read source.
// platform_init calls these before allocating windows.

// ensure_app returns the shared NSApplication, creating the
// autorelease pool and activation policy on first use.
// <AppKit/NSApplication.h>: +sharedApplication,
// -setActivationPolicy: (Regular for a Dock app).
@(private, require_results)
ensure_app :: proc(b: ^Darwin_Backend) -> bool {
	if b.app != nil {
		return true
	}
	if b.pool == nil {
		b.pool = cast(NS.id)msg_send(^NS.Object, cast(^NS.Object)intrinsics.objc_find_class("NSAutoreleasePool"), "alloc")
		if b.pool == nil {
			return false
		}
		b.pool = cast(NS.id)msg_send(^NS.Object, cast(^NS.Object)b.pool, "init")
		if b.pool == nil {
			return false
		}
	}
	app := AppKit.Application_sharedApplication()
	if app == nil {
		return false
	}
	_ = AppKit.Application_setActivationPolicy(app, .Regular)
	b.app = app
	return true
}

// ensure_wake_pipe creates the wake pipe, makes the read end
// non-blocking and joins it to the current run loop through
// a CFSocket read source (<CoreFoundation/CFSocket.h>:
// CFSocketCreateWithNative + CFSocketCreateRunLoopSource).
@(private, require_results)
ensure_wake_pipe :: proc(b: ^Darwin_Backend) -> bool {
	if b.wake_socket != nil {
		return true
	}
	fds: [2]posix.FD
	if posix.pipe(&fds) != posix.result.OK {
		b.wake_r = -1
		b.wake_w = -1
		return false
	}
	b.wake_r = fds[0]
	b.wake_w = fds[1]
	flags := posix.fcntl(b.wake_r, .GETFL)
	if flags >= 0 {
		_ = posix.fcntl(b.wake_r, .SETFL, flags | cffi.int(DARWIN_O_NONBLOCK))
	}
	ctx: CF.SocketContext
	ctx.version = 0
	ctx.info = rawptr(b)
	sock := CF.SocketCreateWithNative(nil, CF.SocketNativeHandle(b.wake_r), CF.OptionFlags(CF.SocketCallBackType.ReadCallBack), wake_socket_callback, &ctx)
	if sock == nil {
		return false
	}
	src := CF.SocketCreateRunLoopSource(nil, sock, 0)
	if src == nil {
		CF.Release(cast(CF.TypeRef)sock)
		return false
	}
	CF.RunLoopAddSource(CF.RunLoopGetCurrent(), src, runloop_default_mode())
	CF.SocketEnableCallBacks(sock, CF.OptionFlags(CF.SocketCallBackType.ReadCallBack))
	b.wake_socket = sock
	b.wake_source = src
	return true
}

