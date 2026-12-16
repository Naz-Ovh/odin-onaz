#+build linux
// Linux TTY driver: raw mode, terminal size, non-blocking reads and restore.
package term

import "core:sys/linux"
import "core:sys/posix"
import "core:sync"

// TTY owns borrowed terminal descriptors and saved restore state.
TTY :: struct {
	in_fd:                  int,
	out_fd:                 int,
	is_open:                bool,
	saved_termios:          posix.termios,
	saved_flags:            linux.Open_Flags,
	flags_saved:            bool,
	raw_active:             bool,
	alt_screen_active:      bool,
	mouse_active:           bool,
	bracketed_paste_active: bool,
	kitty_keyboard_active:  bool,
}

// Signal_Flag is one async-signal-safe pending event bit.
Signal_Flag :: enum u8 {
	Resize,
	Interrupt,
	Terminate,
}

// Signal_Flags is the set of pending terminal signals.
Signal_Flags :: bit_set[Signal_Flag; u8]

@(private)
signal_state: u32
@(private)
signal_hooks_installed: bool
@(private)
old_sigint: posix.sigaction_t
@(private)
old_sigterm: posix.sigaction_t
@(private)
old_sigwinch: posix.sigaction_t

// tty_signal_handler records signal flags only; no I/O runs in the handler.
@(private)
tty_signal_handler :: proc "c" (sig: posix.Signal) {
	bit: u32
	if sig == .SIGINT {
		bit = u32(1) << u8(Signal_Flag.Interrupt)
	} else if sig == .SIGTERM {
		bit = u32(1) << u8(Signal_Flag.Terminate)
	} else if int(sig) == posix.SIGWINCH {
		bit = u32(1) << u8(Signal_Flag.Resize)
	} else {
		return
	}
	// Seq_Cst makes the handler store visible to tty_take_signal_flags readers.
	_ = sync.atomic_or(&signal_state, bit)
}

// tty_install_signal_hooks installs safe handlers for WINCH, INT and TERM.
@(require_results)
tty_install_signal_hooks :: proc() -> Error {
	if signal_hooks_installed {
		return .None
	}
	act := posix.sigaction_t{}
	act.sa_handler = tty_signal_handler
	posix.sigemptyset(&act.sa_mask)
	act.sa_flags = {}
	if posix.sigaction(.SIGINT, &act, &old_sigint) != .OK {
		return .IO_Error
	}
	if posix.sigaction(.SIGTERM, &act, &old_sigterm) != .OK {
		_ = posix.sigaction(.SIGINT, &old_sigint, nil)
		return .IO_Error
	}
	winch_sig := posix.Signal(posix.SIGWINCH)
	if posix.sigaction(winch_sig, &act, &old_sigwinch) != .OK {
		_ = posix.sigaction(.SIGINT, &old_sigint, nil)
		_ = posix.sigaction(.SIGTERM, &old_sigterm, nil)
		return .IO_Error
	}
	signal_hooks_installed = true
	return .None
}

// tty_uninstall_signal_hooks restores the handlers replaced by install.
@(require_results)
tty_uninstall_signal_hooks :: proc() -> Error {
	if !signal_hooks_installed {
		return .None
	}
	err := Error.None
	if posix.sigaction(.SIGINT, &old_sigint, nil) != .OK {
		err = .IO_Error
	}
	if posix.sigaction(.SIGTERM, &old_sigterm, nil) != .OK {
		err = .IO_Error
	}
	if posix.sigaction(posix.Signal(posix.SIGWINCH), &old_sigwinch, nil) != .OK {
		err = .IO_Error
	}
	signal_hooks_installed = false
	return err
}

// tty_take_signal_flags atomically reads and clears pending signal bits.
@(require_results)
tty_take_signal_flags :: proc() -> Signal_Flags {
	raw := sync.atomic_exchange(&signal_state, 0)
	flags: Signal_Flags
	if raw & (u32(1) << u8(Signal_Flag.Resize)) != 0 {
		flags |= {.Resize}
	}
	if raw & (u32(1) << u8(Signal_Flag.Interrupt)) != 0 {
		flags |= {.Interrupt}
	}
	if raw & (u32(1) << u8(Signal_Flag.Terminate)) != 0 {
		flags |= {.Terminate}
	}
	return flags
}

// tty_open binds borrowed descriptors and saves their original terminal mode.
@(require_results)
tty_open :: proc(t: ^TTY, in_fd := posix.STDIN_FILENO, out_fd := posix.STDOUT_FILENO) -> Error {
	if t == nil {
		return .Invalid_Argument
	}
	t^ = {}
	in_i := int(in_fd)
	out_i := int(out_fd)
	if in_i < 0 || out_i < 0 {
		return .Invalid_Argument
	}
	if !posix.isatty(posix.FD(in_i)) || !posix.isatty(posix.FD(out_i)) {
		return .Not_A_TTY
	}
	saved: posix.termios
	if posix.tcgetattr(posix.FD(in_i), &saved) != .OK {
		return .IO_Error
	}
	t.in_fd = in_i
	t.out_fd = out_i
	t.saved_termios = saved
	t.is_open = true
	return .None
}

// tty_close restores every terminal mode and forgets the saved state.
@(require_results)
tty_close :: proc(t: ^TTY) -> Error {
	if t == nil {
		return .Invalid_Argument
	}
	err := tty_restore_all(t)
	t^ = {}
	return err
}

// tty_enter_raw disables canonical mode, echo, signals and output post-processing.
@(require_results)
tty_enter_raw :: proc(t: ^TTY) -> Error {
	if t == nil || !t.is_open {
		return .Not_A_TTY
	}
	if t.raw_active {
		return .None
	}
	raw := t.saved_termios
	raw.c_iflag &~= { .BRKINT, .ICRNL, .INPCK, .ISTRIP, .IXON }
	raw.c_oflag &~= { .OPOST }
	raw.c_lflag &~= { .ECHO, .ICANON, .IEXTEN, .ISIG }
	raw.c_cflag = (raw.c_cflag &~ transmute(posix.CControl_Flags)posix.tcflag_t(posix.CSIZE)) | transmute(posix.CControl_Flags)posix.tcflag_t(posix.CS8)
	raw.c_cc[posix.Control_Char.VMIN] = posix.cc_t(1)
	raw.c_cc[posix.Control_Char.VTIME] = posix.cc_t(0)
	if posix.tcsetattr(posix.FD(t.in_fd), .TCSANOW, &raw) != .OK {
		return .IO_Error
	}
	fd := linux.Fd(t.in_fd)
	flags, ferr := linux.fcntl_getfl(fd, linux.F_GETFL)
	if ferr != .NONE {
		_ = posix.tcsetattr(posix.FD(t.in_fd), .TCSANOW, &t.saved_termios)
		return .IO_Error
	}
	t.saved_flags = flags
	t.flags_saved = true
	if serr := linux.fcntl_setfl(fd, linux.F_SETFL, flags | {.NONBLOCK}); serr != .NONE {
		_ = linux.fcntl_setfl(fd, linux.F_SETFL, flags)
		_ = posix.tcsetattr(posix.FD(t.in_fd), .TCSANOW, &t.saved_termios)
		t.flags_saved = false
		return .IO_Error
	}
	t.raw_active = true
	return .None
}

// tty_leave_raw restores termios and file status flags saved by tty_open.
@(require_results)
tty_leave_raw :: proc(t: ^TTY) -> Error {
	if t == nil || !t.is_open {
		return .Not_A_TTY
	}
	if !t.raw_active && !t.flags_saved {
		return .None
	}
	err := Error.None
	if posix.tcsetattr(posix.FD(t.in_fd), .TCSANOW, &t.saved_termios) != .OK {
		err = .IO_Error
	}
	if t.flags_saved {
		if ferr := linux.fcntl_setfl(linux.Fd(t.in_fd), linux.F_SETFL, t.saved_flags); ferr != .NONE {
			err = .IO_Error
		} else {
			t.flags_saved = false
		}
	}
	if err == .None {
		t.raw_active = false
	}
	return err
}

// tty_size queries the terminal window size via TIOCGWINSZ.
@(require_results)
tty_size :: proc(t: ^TTY) -> (width, height: int, err: Error) {
	if t == nil || !t.is_open {
		return 0, 0, .Not_A_TTY
	}
	Winsize :: struct {
		row:    u16,
		col:    u16,
		xpixel: u16,
		ypixel: u16,
	}
	ws: Winsize
	res := linux.ioctl(linux.Fd(t.out_fd), linux.TIOCGWINSZ, uintptr(&ws))
	if i64(res) < 0 {
		return 0, 0, .IO_Error
	}
	if ws.col == 0 || ws.row == 0 {
		return 0, 0, .Invalid_Size
	}
	return int(ws.col), int(ws.row), .None
}

// tty_write_all writes the whole byte slice, retrying short writes and EINTR.
@(require_results)
tty_write_all :: proc(t: ^TTY, data: []u8) -> Error {
	if t == nil || !t.is_open {
		return .Not_A_TTY
	}
	fd := linux.Fd(t.out_fd)
	offset := 0
	for offset < len(data) {
		n, werr := linux.write(fd, data[offset:])
		if werr == .EINTR {
			continue
		}
		if werr != .NONE {
			return .IO_Error
		}
		if n <= 0 {
			return .IO_Error
		}
		offset += n
	}
	return .None
}

// tty_read_nonblock reads available bytes; no data yields (0, .None).
@(require_results)
tty_read_nonblock :: proc(t: ^TTY, buf: []u8) -> (n: int, err: Error) {
	if t == nil || !t.is_open {
		return 0, .Not_A_TTY
	}
	if len(buf) == 0 {
		return 0, .None
	}
	for {
		count, rerr := linux.read(linux.Fd(t.in_fd), buf)
		if rerr == .EINTR {
			continue
		}
		if rerr == .EAGAIN || rerr == .EWOULDBLOCK {
			return 0, .None
		}
		if rerr != .NONE {
			return 0, .IO_Error
		}
		return count, .None
	}
}

// tty_enable_alt_screen enters or leaves the alternate screen buffer.
@(require_results)
tty_enable_alt_screen :: proc(t: ^TTY, enable := true) -> Error {
	if t == nil || !t.is_open {
		return .Not_A_TTY
	}
	seq := "\x1b[?1049h" if enable else "\x1b[?1049l"
	if werr := tty_write_all(t, transmute([]u8)seq); werr != .None {
		return werr
	}
	t.alt_screen_active = enable
	return .None
}

// tty_enable_mouse toggles SGR mouse reporting.
@(require_results)
tty_enable_mouse :: proc(t: ^TTY, enable := true) -> Error {
	if t == nil || !t.is_open {
		return .Not_A_TTY
	}
	seq := "\x1b[?1000h\x1b[?1002h\x1b[?1006h" if enable else "\x1b[?1000l\x1b[?1002l\x1b[?1006l"
	if werr := tty_write_all(t, transmute([]u8)seq); werr != .None {
		return werr
	}
	t.mouse_active = enable
	return .None
}

// tty_enable_bracketed_paste toggles bracketed paste mode.
@(require_results)
tty_enable_bracketed_paste :: proc(t: ^TTY, enable := true) -> Error {
	if t == nil || !t.is_open {
		return .Not_A_TTY
	}
	seq := "\x1b[?2004h" if enable else "\x1b[?2004l"
	if werr := tty_write_all(t, transmute([]u8)seq); werr != .None {
		return werr
	}
	t.bracketed_paste_active = enable
	return .None
}

// tty_enable_kitty_keyboard pushes or pops kitty keyboard reporting flags.
@(require_results)
tty_enable_kitty_keyboard :: proc(t: ^TTY, enable := true) -> Error {
	if t == nil || !t.is_open {
		return .Not_A_TTY
	}
	seq := "\x1b[>1u" if enable else "\x1b[<u"
	if werr := tty_write_all(t, transmute([]u8)seq); werr != .None {
		return werr
	}
	t.kitty_keyboard_active = enable
	return .None
}

// tty_restore_all unconditionally disables terminal features and restores raw state.
@(require_results)
tty_restore_all :: proc(t: ^TTY) -> Error {
	if t == nil {
		return .Invalid_Argument
	}
	if !t.is_open {
		return .None
	}
	err := Error.None
	write_disable :: proc(tty: ^TTY, seq: string, first: ^Error) {
		if werr := tty_write_all(tty, transmute([]u8)seq); werr != .None && first^ == .None {
			first^ = werr
		}
	}
	write_disable(t, "\x1b[<u", &err)
	write_disable(t, "\x1b[?2004l", &err)
	write_disable(t, "\x1b[?1000l\x1b[?1002l\x1b[?1006l", &err)
	write_disable(t, "\x1b[?1049l", &err)
	write_disable(t, "\x1b[?25h", &err)
	t.kitty_keyboard_active = false
	t.bracketed_paste_active = false
	t.mouse_active = false
	t.alt_screen_active = false
	if lerr := tty_leave_raw(t); lerr != .None && err == .None {
		err = lerr
	}
	return err
}
