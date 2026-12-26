// Per-frame text measurement caches (PF2): unchanged lines,
// words and paragraph layouts are measured once and reused until
// the text bytes, the style, the theme generation or the host
// text interface change. Storage is caller-provided via Config
// (measure_cache/para_cache slices; nil disables caching). Lookups
// allocate nothing and never grow storage. Measure lookup checks
// a set of at most 8 neighbouring entries picked by a seeded
// 128-bit hash and replaces the oldest of the set on a miss;
// paragraph layouts stay a small linear LRU. The 128-bit key
// (two independent 64-bit hashes seeded per Context) makes an
// accidental or prepared collision impractical; the gfx text
// engine compares exact bytes where that is the shared authority.
// Errors are never cached.
package ui

import "base:intrinsics"

// MEASURE_CACHE_MAX bounds cached single-string widths.
MEASURE_CACHE_MAX :: 256

// PARA_CACHE_MAX bounds cached paragraph layouts (line breaks).
PARA_CACHE_MAX :: 4

// MEASURE_CACHE_WAYS is the number of neighbouring entries per hash set.
@(private = "file")
MEASURE_CACHE_WAYS :: 8

// Measure_Cache_Entry is one cached width for one exact string.
Measure_Cache_Entry :: struct {
	valid:     bool,
	bold:      bool,
	italic:    bool,
	weight:    i16,
	hash:      u64,
	hash2:     u64,
	len_:      int,
	size_px:   i32,
	width:     i32,
	theme_gen: u32,
	tick:      u32,
	iface:     uintptr,
}

// Para_Cache_Entry is one cached paragraph layout: the full line
// list for one (text, style, opts) request.
Para_Cache_Entry :: struct {
	valid:     bool,
	bold:      bool,
	italic:    bool,
	weight:    i16,
	ellipsis:  bool,
	hash:      u64,
	hash2:     u64,
	len_:      int,
	size_px:   i32,
	max_w:     i32,
	max_lines: i32,
	align:     Align,
	count:     int,
	theme_gen: u32,
	iface:     uintptr,
	tick:      u32,
	lines:     [MAX_PARA_LINES]Para_Line,
}

// hash_mix64 is the splitmix64 avalanche finalizer.
@(private, require_results)
hash_mix64 :: #force_inline proc(z_in: u64) -> u64 {
	z := (z_in ~ (z_in >> 30)) * 0xbf58476d1ce4e5b9
	return z ~ (z >> 31)
}

// text_key128 returns two independent 64-bit hashes of text,
// seeded from the Context address and reading 8-byte chunks.
@(private, require_results)
text_key128 :: #force_inline proc(ctx: ^Context, text: string) -> (u64, u64) {
	p := u64(uintptr(ctx))
	h1 := p * 0x9e3779b97f4a7c15 ~ 0x243f6a8885a308d3
	h2 := p * 0xc2b2ae3d27d4eb4f ~ 0x13198a2e03707344
	n := len(text)
	h1 ~= u64(n) * 0x9e3779b97f4a7c15
	h2 ~= u64(n) * 0xc2b2ae3d27d4eb4f
	if n >= 8 {
		i := 0
		for i + 8 <= n {
			w := intrinsics.unaligned_load(cast(^u64)rawptr(raw_data(text[i:])))
			h1 = (h1 ~ w) * 0x9e3779b185ebca87
			h1 ~= h1 >> 29
			h2 = (h2 ~ (w * 0xbf58476d1ce4e5b9)) * 0xc2b2ae3d27d4eb4f
			h2 ~= h2 >> 31
			i += 8
		}
		if i < n {
			w := intrinsics.unaligned_load(cast(^u64)rawptr(raw_data(text[n - 8:])))
			h1 = (h1 ~ w) * 0xc2b2ae3d27d4eb4f
			h1 ~= h1 >> 31
			h2 = (h2 ~ (w * 0x94d049bb133111eb)) * 0x9e3779b185ebca87
			h2 ~= h2 >> 29
		}
	} else if n >= 4 {
		a := intrinsics.unaligned_load(cast(^u32)rawptr(raw_data(text)))
		b := intrinsics.unaligned_load(cast(^u32)rawptr(raw_data(text[n - 4:])))
		w := u64(a) | (u64(b) << 32)
		h1 = (h1 ~ w) * 0xc2b2ae3d27d4eb4f
		h1 ~= h1 >> 31
		h2 = (h2 ~ (w * 0x9e3779b97f4a7c15)) * 0xc2b2ae3d27d4eb4f
		h2 ~= h2 >> 29
	} else if n > 0 {
		w := u64(text[0])
		if n > 1 {
			w |= u64(text[1]) << 8
		}
		if n > 2 {
			w |= u64(text[2]) << 16
		}
		h1 = (h1 ~ w) * 0xc2b2ae3d27d4eb4f
		h1 ~= h1 >> 31
		h2 = (h2 ~ (w * 0x9e3779b97f4a7c15)) * 0xc2b2ae3d27d4eb4f
		h2 ~= h2 >> 29
	}
	return hash_mix64(h1), hash_mix64(h2)
}

// mcache_match reports whether an entry matches the searched keys.
@(private, require_results)
mcache_match :: #force_inline proc(
	e: ^Measure_Cache_Entry,
	hash, hash2: u64,
	length: int,
	style: Text_Style,
	theme_gen: u32,
	iface: uintptr,
) -> bool {
	return e.hash == hash && e.hash2 == hash2 && e.valid && e.len_ == length &&
		e.size_px == style.size_px && e.bold == style.bold && e.italic == style.italic &&
		e.weight == style.weight && e.theme_gen == theme_gen && e.iface == iface
}

// measure_w_cached returns the host measure width for text under
// style from a hash set of at most 8 entries in constant time.
@(require_results)
measure_w_cached :: proc(ctx: ^Context, text: string, style: Text_Style) -> (i32, Error) {
	if ctx == nil || ctx.text.measure == nil {
		return 0, Ui_Error.Text_Failed
	}
	n := len(ctx.mcache)
	if n == 0 {
		w, _, err := ctx.text.measure(ctx.text.ctx, text, style)
		if err != nil {
			return 0, err
		}
		return w, nil
	}
	hash, hash2 := text_key128(ctx, text)
	iface := uintptr(ctx.text.ctx)
	start := int(hash & u64(n - 1)) if (n & (n - 1)) == 0 else int(hash % u64(n))
	ways := min(MEASURE_CACHE_WAYS, n)
	slot := -1
	oldest: u32 = max(u32)
	stamp := mcache_touch(ctx)
	for i in 0 ..< ways {
		idx := start + i
		if idx >= n {
			idx -= n
		}
		e := &ctx.mcache[idx]
		if !e.valid {
			slot = idx
			break
		}
		if mcache_match(e, hash, hash2, len(text), style, ctx.theme_gen, iface) {
			if e.tick != stamp {
				e.tick = stamp
			}
			return e.width, nil
		}
		if slot < 0 || e.tick < oldest {
			oldest = e.tick
			slot = idx
		}
	}
	w, _, err := ctx.text.measure(ctx.text.ctx, text, style)
	if err != nil {
		return 0, err
	}
	e := &ctx.mcache[slot]
	e.valid = true
	e.bold = style.bold
	e.italic = style.italic
	e.weight = style.weight
	e.hash = hash
	e.hash2 = hash2
	e.len_ = len(text)
	e.size_px = style.size_px
	e.width = w
	e.theme_gen = ctx.theme_gen
	e.iface = iface
	e.tick = stamp
	return w, nil
}

// mcache_touch uses the frame stamp as recency.
mcache_touch :: proc(ctx: ^Context) -> u32 {
	return ctx.frame_stamp
}

pcache_touch :: proc(ctx: ^Context) -> u32 {
	return ctx.frame_stamp
}

// pcache_slot picks a free entry or the least-recently-used one.
pcache_slot :: proc(ctx: ^Context) -> int {
	slot := 0
	oldest: u32 = max(u32)
	for &e, i in ctx.pcache {
		if !e.valid {
			return i
		}
		if e.tick < oldest {
			oldest = e.tick
			slot = i
		}
	}
	return slot
}

// para_cache_match reports whether an entry matches the paragraph key.
para_cache_match :: proc(e: ^Para_Cache_Entry, ctx: ^Context, hash, hash2: u64, length: int, style: Text_Style, opts: Para_Opts) -> bool {
	return e.valid && e.hash == hash && e.hash2 == hash2 && e.len_ == length &&
		e.size_px == style.size_px && e.bold == style.bold && e.italic == style.italic &&
		e.theme_gen == ctx.theme_gen && e.iface == uintptr(ctx.text.ctx) &&
		e.weight == style.weight && e.max_w == opts.max_w && e.max_lines == opts.max_lines &&
		e.align == opts.align && e.ellipsis == opts.ellipsis
}

// para_cache_get copies a cached layout into out (when given) and
// returns the total line count. ok is false on a miss.
para_cache_get :: proc(ctx: ^Context, text: string, style: Text_Style, opts: Para_Opts, out: []Para_Line) -> (count: int, ok: bool) {
	hash, hash2 := text_key128(ctx, text)
	for &e in ctx.pcache {
		if para_cache_match(&e, ctx, hash, hash2, len(text), style, opts) {
			e.tick = pcache_touch(ctx)
			n := min(e.count, len(out))
			if n > 0 {
				copy(out, e.lines[:n])
			}
			return e.count, true
		}
	}
	return 0, false
}

// para_cache_put stores a complete layout (count <= len(lines)).
para_cache_put :: proc(ctx: ^Context, text: string, style: Text_Style, opts: Para_Opts, lines: []Para_Line, count: int) {
	if len(ctx.pcache) == 0 || count < 0 || count > MAX_PARA_LINES || count > len(lines) {
		return
	}
	hash, hash2 := text_key128(ctx, text)
	slot := 0
	found := false
	for &e, i in ctx.pcache {
		if para_cache_match(&e, ctx, hash, hash2, len(text), style, opts) {
			slot = i
			found = true
			break
		}
	}
	if !found {
		slot = pcache_slot(ctx)
	}
	e := &ctx.pcache[slot]
	e^ = {}
	e.valid = true
	e.bold = style.bold
	e.italic = style.italic
	e.weight = style.weight
	e.ellipsis = opts.ellipsis
	e.hash = hash
	e.hash2 = hash2
	e.len_ = len(text)
	e.size_px = style.size_px
	e.max_w = opts.max_w
	e.max_lines = opts.max_lines
	e.align = opts.align
	e.count = count
	e.theme_gen = ctx.theme_gen
	e.iface = uintptr(ctx.text.ctx)
	e.tick = pcache_touch(ctx)
	if count > 0 {
		copy(e.lines[:count], lines[:count])
	}
}
