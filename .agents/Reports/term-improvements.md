# Terminal library improvement ideas

Source: [Tern review, cc784fe](https://github.com/stencil-hq/tern/tree/cc784fe055fa94c7c43ddeeb17d7669722d9989a). These are proposals to verify against `lib/term` and `lib/term/widget`. Tern hosts terminal applications; Onaz produces TUI output.

| Priority | Improvement | What to verify |
|---|---|---|
| P0 | Terminal reply parsing | In `parser.odin`, test split, malformed and oversized APC/DCS/PM/SOS strings. Keep payloads out of keyboard events, preserve Alt input and bound parser memory. |
| P0 | Synchronized rendering recovery | Inject partial writes after synchronized output begins. Check `render.odin` and TTY backends for error propagation, best-effort exit from mode 2026 and a clean repaint on recovery. |
| P1 | Grapheme width and storage | In `cell.odin`, test VS15/16, joined emoji, flags, skin tones and long combining sequences. Check Odin's existing UTF-8 behavior before adding overrides. |
| P1 | Text reflow on resize | In `widget`, anchor scroll, selection and cursor to logical text positions. Test shrinking and widening without splitting wide glyphs. |
| P1 | Rich text styling | Evaluate underline variants, underline colors and OSC 8 links. Sanitize targets, support basic styling as fallback and measure per-cell memory cost. |
| P2 | Optional Tern Semantic Protocol | Evaluate capability negotiation and per-feature fallback. Verify ordinary ANSI output when the terminal ignores the probe or supports only some features. |
