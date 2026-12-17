// Per-frame text measurement caches (PF2): unchanged lines,
// words and paragraph layouts are measured once and reused until
// the text bytes, the style, the theme generation or the host
// text interface change. Storage is caller-provided via Config
// (measure_cache/para_cache slices, sized MEASURE_CACHE_MAX /
// PARA_CACHE_MAX; nil disables caching, which is today's
// behaviour) and is cleared by context_reset; lookups allocate
// nothing and never grow storage. Keys are a 64-bit FNV-1a hash of the exact
// text bytes plus length, style, theme generation and the host
// text context pointer, so an edited line re-measures while its
// untouched neighbours stay cached. Errors are never cached.
package ui

// MEASURE_CACHE_MAX bounds cached single-string widths; the
// least-recently-used entry is evicted past the cap.
MEASURE_CACHE_MAX :: 256

// PARA_CACHE_MAX bounds cached paragraph layouts (line breaks).
PARA_CACHE_MAX :: 4

// Measure_Cache_Entry is one cached width for one exact string.
Measure_Cache_Entry :: struct {
	valid:     bool,
	bold:      bool,
	italic:    bool,
	weight:    i16,
	hash:      u64,
	len_:      int,
	size_px:   i32,
	width:     i32,
	theme_gen: u32,
	iface:     uintptr,
	tick:      u32,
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

// text_hash64 is FNV-1a over the bytes with the length folded in
// last, so equal hashes imply equal bytes for every practical
// input the caches are used on (the same keying the gfx shaped
// run cache uses).
text_hash64 :: proc(text: string) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for i in 0..<len(text) {
		h ~= u64(text[i])
		h *= 0x100000001b3
	}
	h ~= u64(len(text)) + 0x9e3779b97f4a7c15
	h ~= h >> 29
	h *= 0xbf58476d1ce4e5b9
	h ~= h >> 32
	return h
}

// measure_w_cached returns the host measure width for text under
// style, serving repeats from the Context cache. The height the
// host would return is intentionally not cached: every call site
// that uses this helper reads line height from text metrics.
@(require_results)
measure_w_cached :: proc(ctx: ^Context, text: string, style: Text_Style) -> (i32, Error) {
	if ctx == nil || ctx.text.measure == nil {
		return 0, Ui_Error.Text_Failed
	}
	hash := text_hash64(text)
	iface := uintptr(ctx.text.ctx)
	for &e in ctx.mcache {
		if e.valid && e.hash == hash && e.len_ == len(text) && e.size_px == style.size_px &&
		   e.bold == style.bold && e.italic == style.italic && e.weight == style.weight && e.theme_gen == ctx.theme_gen &&
		   e.iface == iface {
			e.tick = mcache_touch(ctx)
			return e.width, nil
		}
	}
	w, _, err := ctx.text.measure(ctx.text.ctx, text, style)
	if err != nil {
		return 0, err
	}
	if len(ctx.mcache) == 0 {
		return w, nil // caching disabled (nil Config storage)
	}
	slot := mcache_slot(ctx)
	e := &ctx.mcache[slot]
	e.valid = true
	e.bold = style.bold
	e.italic = style.italic
	e.weight = style.weight
	e.hash = hash
	e.len_ = len(text)
	e.size_px = style.size_px
	e.width = w
	e.theme_gen = ctx.theme_gen
	e.iface = iface
	e.tick = mcache_touch(ctx)
	return w, nil
}

// LRU recency uses the frame stamp (one increment per
// frame_begin): entries touched in the same frame share a
// tick and evict in slot order, which is close enough for a
// cache whose entries are rewritten every frame anyway.
mcache_touch :: proc(ctx: ^Context) -> u32 {
	return ctx.frame_stamp
}

// mcache_slot picks a free entry or the least-recently-used one.
mcache_slot :: proc(ctx: ^Context) -> int {
	slot := 0
	oldest: u32 = max(u32)
	for &e, i in ctx.mcache {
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

para_cache_match :: proc(e: ^Para_Cache_Entry, ctx: ^Context, hash: u64, text: string, style: Text_Style, opts: Para_Opts) -> bool {
	return e.valid && e.hash == hash && e.len_ == len(text) && e.size_px == style.size_px &&
		e.bold == style.bold && e.italic == style.italic && e.theme_gen == ctx.theme_gen &&
		e.iface == uintptr(ctx.text.ctx) && e.weight == style.weight && e.max_w == opts.max_w &&
		e.max_lines == opts.max_lines && e.align == opts.align && e.ellipsis == opts.ellipsis
}

// para_cache_get copies a cached layout into out (when given) and
// returns the total line count. ok is false on a miss.
para_cache_get :: proc(ctx: ^Context, text: string, style: Text_Style, opts: Para_Opts, out: []Para_Line) -> (count: int, ok: bool) {
	hash := text_hash64(text)
	for &e in ctx.pcache {
		if para_cache_match(&e, ctx, hash, text, style, opts) {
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
	hash := text_hash64(text)
	slot := 0
	found := false
	for &e, i in ctx.pcache {
		if para_cache_match(&e, ctx, hash, text, style, opts) {
			slot = i
			found = true
			break
		}
	}
	if !found {
		slot = pcache_slot(ctx)
	}
	e := &ctx.pcache[slot]
	e.valid = true
	e.bold = style.bold
	e.italic = style.italic
	e.weight = style.weight
	e.ellipsis = opts.ellipsis
	e.hash = hash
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
