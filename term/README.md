# onaz:term — core terminal layer (Part 1)

Pure-Odin terminal core for terminal UIs: an inline-cell double-buffered
screen, a grapheme-aware diff renderer, a zero-allocation sans-I/O input
parser, and a Linux TTY driver with guaranteed restore. It has no widget
or layout layer (that is `onaz:term/widget`).

## Files

| File | Responsibility |
| --- | --- |
| `cell.odin` | `Error`, `Color`, `Style`, inline `Cell`, grapheme width helpers |
| `screen.odin` | Double-buffered `Screen`, resize/clear/print, wide-glyph repair |
| `render.odin` | Sans-I/O `render_diff`, cursor moves, minimal SGR deltas, mode 2026 |
| `parser.odin` | Incremental key/UTF-8/escape/paste state machine and public input types |
| `parser_decode.odin` | CSI, SS3, kitty keyboard and SGR mouse decoders |
| `tty_linux.odin` | Linux raw mode, `TIOCGWINSZ`, non-blocking read, restore, safe signal flags |
| `tty_other.odin` | Portable `.Unsupported` TTY stubs for cross-checks |

The core files (`cell`, `screen`, `render`, `parser`, `parser_decode`) are
OS-agnostic: no `foreign`, no OS APIs, no `when ODIN_OS`. Only
`tty_linux.odin` and `tty_other.odin` touch the platform.

## API overview

### Screen and cells

- `Cell` stores one grapheme inline in `[32]u8` (`text`, `len`, `width`,
  `style`), so drawing never allocates per cell. A width-2 glyph has a
  trailing continuation cell with `width == 0`, `len == 0`.
- `screen_init(&s, width, height, allocator)` allocates `front` and `back`
  once; `screen_resize` reallocates only when dimensions change, and a
  same-size resize is a no-op. `screen_destroy` frees both buffers and
  resets `s`.
- `screen_clear` blanks `back`; `screen_invalidate` forces the next render
  to repaint every cell. `screen_set_cell` accepts a grapheme string with
  optional `Style` (or a prepared `Cell` overload), repairing any wide-glyph
  partner it overwrites. `screen_print_str` segments UTF-8 graphemes with
  `core:unicode/utf8`, measures cluster width, wraps, and clips.
- `text_width` measures a whole string by grapheme clusters;
  `grapheme_width` measures one cluster.

### Diff renderer

`Render_Options{sync_output, cursor_visible, cursor_x, cursor_y}` controls
one frame. `render_diff(s, out, opts) -> (written, err)`:

- emits only changed cells and minimal SGR style deltas;
- tracks the terminal cursor and style across frames, so an unchanged frame
  writes **0 bytes** (even with `sync_output` enabled);
- wraps non-empty frames in `\x1b[?2026h` / `\x1b[?2026l` when
  `sync_output` is true;
- skips continuation cells and redraws whole width-2 glyphs;
- checks every write against `len(out)`. If `out` is too small it returns
  `.Output_Too_Small` with `written == 0` and leaves `front`, `back`, and
  all commit state untouched;
- swaps `back` into `front` and mirrors the new frame into `back` after a
  successful commit, so both buffers start synchronized for the next frame.

### Input parser

`Parser` is incremental and allocates nothing. `parser_init(&p)` resets it;
`parser_next(&p, input) -> (ev, consumed, ok)` reads one `Event` at a time.
An incomplete trailing sequence is retained inside `Parser` and reported as
`ok == false, consumed == len(input)`; callers feed the next chunk into the
same parser. Complete sequences return the bytes consumed from `input`.

Handled input: UTF-8 runes (including split chunks), C0 controls, arrows,
Home/End/PageUp/PageDown/Insert/Delete/F1–F12, CSI/SS3 modifiers, kitty
keyboard `CSI u` with codepoint/alternate-key fields, modifier bits and
press/repeat/release event types, SGR mouse (`CSI < b ; x ; y M/m`) with
zero-based coordinates and zero-based buttons, bracketed paste (`CSI 200~` …
`CSI 201~`), and OSC/DCS/charset sequences are skipped.

Bracketed paste data borrows a slice of the caller's feed buffer when the
whole paste is present in that call. If a paste is split across feed calls,
the parser buffers up to `PASTE_BUFFER_CAP` bytes and returns a slice of its
own buffer; longer cross-chunk pastes are truncated at the cap. Single-chunk
pastes have no cap.

Mouse coordinates and cursor coordinates are zero-based. SGR mouse buttons:
0 left, 1 middle, 2 right, 3 none/move; wheel events use `Scroll_Up` /
`Scroll_Down` with button 0/1.

### Linux TTY driver

`TTY` borrows input/output descriptors (default stdin/stdout), verifies
`isatty`, and saves the original `termios`. `tty_enter_raw` clears canonical
mode, echo, signals, input translations and output post-processing, sets
8-bit characters and `O_NONBLOCK`; `tty_leave_raw` restores both. The
`tty_enable_*` helpers write alternate-screen, SGR mouse, bracketed-paste
and kitty-keyboard sequences, and `tty_restore_all` attempts every disable
sequence, shows the cursor and leaves raw mode unconditionally, even if one
step fails. `tty_close` calls restore and clears the handle.

`tty_size` uses `TIOCGWINSZ`; `tty_read_nonblock` returns `(0, .None)` when
no data is ready; `tty_write_all` handles short writes and `EINTR`.
`tty_install_signal_hooks` / `tty_uninstall_signal_hooks` install and
restore `SIGWINCH`, `SIGINT`, and `SIGTERM` handlers that only set atomic
bits; `tty_take_signal_flags` atomically reads and clears them.

On non-Linux targets `tty_other.odin` provides the same symbols as clean
`.Unsupported` stubs so `windows_amd64` and `darwin_arm64` cross-check.

## Benchmarks

Measured 2026-12-17 with `odin run tools/bench_term -collection:onaz=. -o:speed`
on Linux 7.3.0-15-generic x86_64, Intel(R) Core(TM) i3-10100 CPU @ 3.60GHz,
Odin `dev-2026-12-nightly:709b1cf`.

The harness measures each scenario in-process, resets peak RSS via
`/proc/self/clear_refs` before timing, and reports peak VmHWM in KiB.
`Bytes/frame` is the average `render_diff` output per frame (0 for an
unchanged frame). For the parser scenario it is the input stream bytes per
pass. `FPS` is `1e9 / Wall ns/frame`.

| Scenario | Grid | Bytes/frame | Wall ns/frame | CPU ns/frame | FPS | VmHWM KiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Full-screen redraw | 80x24 | 2095.0 | 71026.5 | 71028.6 | 14079 | 2644 |
| Full-screen redraw | 200x50 | 10357.0 | 373719.5 | 373714.2 | 2676 | 3524 |
| 1 cell update | 80x24 | 31.0 | 10376.7 | 10376.5 | 96370 | 2716 |
| 1 line update | 80x24 | 34.5 | 12651.9 | 12652.1 | 79040 | 2716 |
| 10 cell update | 80x24 | 112.0 | 12207.2 | 12207.4 | 81919 | 2716 |
| Unchanged frame | 80x24 | 0.0 | 4919.8 | 4918.9 | 203259 | 2716 |
| Dashboard widgets | 80x24 | 507.7 | 52976.1 | 52844.6 | 18876 | 2720 |
| Input parser | mixed 111 B stream | 111.0 | 307.7 | 308.0 | 3249488 | 2720 |

Full-screen redraws force a full repaint with `screen_invalidate` and
mode 2026 sync. The dashboard scenario lays out and renders `Block`,
`Table`, `List`, `Sparkline`, `Gauge`, `Paragraph` and `Scrollbar`
every frame. The unchanged frame scenario confirms the diff renderer emits
zero bytes. Reference comparison against libvaxis and termbox2 has not been
run because neither is installed on this machine.

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Targeted package check | pass 2026-12-17 | pass 2026-12-17 (cross-check build) | pass 2026-12-17 (cross-check build) | `odin check term` with full vet flags |
| Unit tests | pass 2026-12-17 | not run | not run | 11 tests: parser recordings, wide glyphs, diff minimality, mode 2026, output-too-small, randomized fuzz, fuzz corpus regression |
| Fuzz: input parser | pass 2026-12-17 | not run | not run | 100,000 deterministic random inputs plus 28 seed files (1,928 bytes) fed whole-buffer and byte-by-byte; zero panics, hangs or leaks |
| Benchmark harness (`tools/bench_term`) | pass 2026-12-17 | pass 2026-12-17 (cross-check build) | pass 2026-12-17 (cross-check build) | `-o:speed` results in Benchmarks; reference comparison vs libvaxis/termbox2 not run |
| Live terminals (Ghostty/kitty/foot/xterm/Linux console) | not run | not run | not run | manual verification pending (headless environment) |
| Live TTY raw-mode integration | not run | not run | not run | requires a real terminal; driver code cross-checks and returns `.Not_A_TTY` on pipes |
