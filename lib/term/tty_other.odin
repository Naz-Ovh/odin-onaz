#+build !linux
// Stub TTY driver for non-Linux targets so onaz:term cross-checks cleanly.
package term

// TTY is the portable stub handle on non-Linux targets.
TTY :: struct {
	in_fd:                  int,
	out_fd:                 int,
	is_open:                bool,
	raw_active:             bool,
	alt_screen_active:      bool,
	mouse_active:           bool,
	bracketed_paste_active: bool,
	kitty_keyboard_active:  bool,
}

// Signal_Flag is one pending signal bit in the portable stub.
Signal_Flag :: enum u8 {
	Resize,
	Interrupt,
	Terminate,
}

// Signal_Flags is the set of pending terminal signals.
Signal_Flags :: bit_set[Signal_Flag; u8]

// tty_install_signal_hooks is unsupported outside the Linux driver.
@(require_results)
tty_install_signal_hooks :: proc() -> Error {
	return .Unsupported
}

// tty_uninstall_signal_hooks is unsupported outside the Linux driver.
@(require_results)
tty_uninstall_signal_hooks :: proc() -> Error {
	return .Unsupported
}

// tty_take_signal_flags returns no pending flags in the stub.
@(require_results)
tty_take_signal_flags :: proc() -> Signal_Flags {
	return {}
}

// tty_open is unsupported outside the Linux driver.
@(require_results)
tty_open :: proc(t: ^TTY, in_fd := 0, out_fd := 1) -> Error {
	_ = t
	_ = in_fd
	_ = out_fd
	return .Unsupported
}

// tty_close is a safe no-op in the portable stub.
@(require_results)
tty_close :: proc(t: ^TTY) -> Error {
	if t == nil {
		return .Invalid_Argument
	}
	t^ = {}
	return .None
}

// tty_enter_raw is unsupported outside the Linux driver.
@(require_results)
tty_enter_raw :: proc(t: ^TTY) -> Error {
	_ = t
	return .Unsupported
}

// tty_leave_raw is unsupported outside the Linux driver.
@(require_results)
tty_leave_raw :: proc(t: ^TTY) -> Error {
	_ = t
	return .Unsupported
}

// tty_size is unsupported outside the Linux driver.
@(require_results)
tty_size :: proc(t: ^TTY) -> (width, height: int, err: Error) {
	_ = t
	return 0, 0, .Unsupported
}

// tty_write_all is unsupported outside the Linux driver.
@(require_results)
tty_write_all :: proc(t: ^TTY, data: []u8) -> Error {
	_ = t
	_ = data
	return .Unsupported
}

// tty_read_nonblock is unsupported outside the Linux driver.
@(require_results)
tty_read_nonblock :: proc(t: ^TTY, buf: []u8) -> (n: int, err: Error) {
	_ = t
	_ = buf
	return 0, .Unsupported
}

// tty_enable_alt_screen is unsupported outside the Linux driver.
@(require_results)
tty_enable_alt_screen :: proc(t: ^TTY, enable := true) -> Error {
	_ = t
	_ = enable
	return .Unsupported
}

// tty_enable_mouse is unsupported outside the Linux driver.
@(require_results)
tty_enable_mouse :: proc(t: ^TTY, enable := true) -> Error {
	_ = t
	_ = enable
	return .Unsupported
}

// tty_enable_bracketed_paste is unsupported outside the Linux driver.
@(require_results)
tty_enable_bracketed_paste :: proc(t: ^TTY, enable := true) -> Error {
	_ = t
	_ = enable
	return .Unsupported
}

// tty_enable_kitty_keyboard is unsupported outside the Linux driver.
@(require_results)
tty_enable_kitty_keyboard :: proc(t: ^TTY, enable := true) -> Error {
	_ = t
	_ = enable
	return .Unsupported
}

// tty_restore_all is a safe no-op in the portable stub.
@(require_results)
tty_restore_all :: proc(t: ^TTY) -> Error {
	if t == nil {
		return .Invalid_Argument
	}
	t^ = {}
	return .None
}
