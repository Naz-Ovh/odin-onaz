// Bounded LRU cache of shaped one-line runs (PF2): measure and
// draw re-shape the same visible lines every frame, so the
// HarfBuzz/DirectWrite result for an exact (text, pixel size,
// bold engine, font-set size) request is kept in engine-owned
// storage and handed out as a borrowed slice. No allocation
// happens on a hit. The owning shape() entry point still
// returns a caller-owned copy for callers that delete it; the
// borrowed slices live until their entry is evicted (the entry
// just handed out is most-recently-used, so a nested insert
// during draw cannot evict it) or the engine unloads.
package text

import "base:runtime"

// SHAPE_CACHE_MAX bounds cached shaped runs per engine.
SHAPE_CACHE_MAX :: 128

// SHAPE_CACHE_GLYPH_MAX refuses to cache runs longer than this.
SHAPE_CACHE_GLYPH_MAX :: 1024

// Shape_Cache_Entry is one cached shaped run. glyphs is owned
// by the engine (engine allocator), never by callers.
Shape_Cache_Entry :: struct {
	valid:  bool,
	bold:   bool,
	hash:   u64,
	len_:   int,
	px:     i32,
	fonts:  int,
	tick:   u32,
	glyphs: []Shaped_Glyph,
}

shape_hash64 :: proc(text: string) -> u64 {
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

@(private, require_results)
shape_cache_touch :: proc(e: ^Engine) -> u32 {
	e.shape_tick += 1
	if e.shape_tick == 0 {
		for &en in e.shaped {
			en.tick = 0
		}
		e.shape_tick = 1
	}
	return e.shape_tick
}

// shape_cache_get returns the borrowed glyphs for text at the
// engine's current pixel size, or ok=false on a miss.
@(private, require_results)
shape_cache_get :: proc(e: ^Engine, text: string) -> ([]Shaped_Glyph, bool) {
	hash := shape_hash64(text)
	for &en in e.shaped {
		if en.valid && en.hash == hash && en.len_ == len(text) && en.px == e.px &&
		   en.bold == e.bold && en.fonts == e.shape_fonts {
			en.tick = shape_cache_touch(e)
			return en.glyphs, true
		}
	}
	return nil, false
}

// shape_cache_put copies glyphs into engine-owned storage and
// returns the borrowed stored slice (nil when not cached).
@(private, require_results)
shape_cache_put :: proc(e: ^Engine, text: string, glyphs: []Shaped_Glyph) -> []Shaped_Glyph {
	if len(glyphs) > SHAPE_CACHE_GLYPH_MAX {
		return nil
	}
	slot := -1
	oldest: u32 = max(u32)
	for &en, i in e.shaped {
		if !en.valid {
			slot = i
			break
		}
		if en.tick < oldest {
			oldest = en.tick
			slot = i
		}
	}
	if slot < 0 {
		return nil
	}
	en := &e.shaped[slot]
	if en.valid && en.glyphs != nil {
		delete(en.glyphs, e.allocator)
	}
	stored: []Shaped_Glyph
	if len(glyphs) > 0 {
		stored = make([]Shaped_Glyph, len(glyphs), e.allocator)
		if stored == nil {
			en.valid = false
			en.glyphs = nil
			return nil
		}
		copy(stored, glyphs)
	}
	en.valid = true
	en.bold = e.bold
	en.hash = shape_hash64(text)
	en.len_ = len(text)
	en.px = e.px
	en.fonts = e.shape_fonts
	en.tick = shape_cache_touch(e)
	en.glyphs = stored
	return stored
}

// PARA_SHAPE_CACHE_MAX bounds cached paragraph shapings per
// engine (plain, unstyled paragraphs only: the shaped
// clusters/advances/metrics for one exact text at one size).
PARA_SHAPE_CACHE_MAX :: 4

// PARA_SHAPE_CACHE_CLUSTER_MAX refuses longer paragraphs.
PARA_SHAPE_CACHE_CLUSTER_MAX :: 16384

// Para_Shape_Cache_Entry is one cached paragraph shaping;
// clusters/advances are engine-owned copies.
Para_Shape_Cache_Entry :: struct {
	valid:    bool,
	bold:     bool,
	hash:     u64,
	len_:     int,
	px:       i32,
	fonts:    int,
	tick:     u32,
	clusters: []Cluster,
	advances: []i32,
	pm:       Paragraph_Metrics,
}

para_shape_touch :: proc(e: ^Engine) -> u32 {
	e.pshape_tick += 1
	if e.pshape_tick == 0 {
		for &en in e.pshaped {
			en.tick = 0
		}
		e.pshape_tick = 1
	}
	return e.pshape_tick
}

// para_shape_cache_get returns caller-owned copies (allocated
// with allocator) of a cached shaping, or ok=false on a miss.
@(private, require_results)
para_shape_cache_get :: proc(e: ^Engine, text: string, allocator: runtime.Allocator) -> ([]Cluster, []i32, Paragraph_Metrics, bool) {
	hash := shape_hash64(text)
	for &en in e.pshaped {
		if en.valid && en.hash == hash && en.len_ == len(text) && en.px == e.px &&
		   en.bold == e.bold && en.fonts == e.shape_fonts {
			cl := make([]Cluster, len(en.clusters), allocator)
			if len(en.clusters) > 0 && cl == nil {
				return nil, nil, {}, false
			}
			copy(cl, en.clusters)
			ad := make([]i32, len(en.advances), allocator)
			if len(en.advances) > 0 && ad == nil {
				delete(cl, allocator)
				return nil, nil, {}, false
			}
			copy(ad, en.advances)
			en.tick = para_shape_touch(e)
			return cl, ad, en.pm, true
		}
	}
	return nil, nil, {}, false
}

// para_shape_cache_put stores engine-owned copies of a fresh
// shaping (skipped silently when overlong or unallocatable).
@(private)
para_shape_cache_put :: proc(e: ^Engine, text: string, clusters: []Cluster, advances: []i32, pm: Paragraph_Metrics) {
	if len(clusters) > PARA_SHAPE_CACHE_CLUSTER_MAX {
		return
	}
	slot := -1
	oldest: u32 = max(u32)
	for &en, i in e.pshaped {
		if !en.valid {
			slot = i
			break
		}
		if en.tick < oldest {
			oldest = en.tick
			slot = i
		}
	}
	if slot < 0 {
		return
	}
	en := &e.pshaped[slot]
	if en.valid {
		if en.clusters != nil {
			delete(en.clusters, e.allocator)
		}
		if en.advances != nil {
			delete(en.advances, e.allocator)
		}
	}
	cl: []Cluster
	if len(clusters) > 0 {
		cl = make([]Cluster, len(clusters), e.allocator)
		if cl == nil {
			en.valid = false
			en.clusters = nil
			en.advances = nil
			return
		}
		copy(cl, clusters)
	}
	ad: []i32
	if len(advances) > 0 {
		ad = make([]i32, len(advances), e.allocator)
		if ad == nil {
			delete(cl, e.allocator)
			en.valid = false
			en.clusters = nil
			en.advances = nil
			return
		}
		copy(ad, advances)
	}
	en.valid = true
	en.bold = e.bold
	en.hash = shape_hash64(text)
	en.len_ = len(text)
	en.px = e.px
	en.fonts = e.shape_fonts
	en.tick = para_shape_touch(e)
	en.clusters = cl
	en.advances = ad
	en.pm = pm
}

// para_shape_cache_clear frees every cached shaping (unload).
@(private)
para_shape_cache_clear :: proc(e: ^Engine) {
	for &en in e.pshaped {
		if en.valid {
			if en.clusters != nil {
				delete(en.clusters, e.allocator)
			}
			if en.advances != nil {
				delete(en.advances, e.allocator)
			}
		}
		en = {}
	}
	e.pshape_tick = 0
}

// shape_cache_clear frees every cached run (engine unload).
@(private)
shape_cache_clear :: proc(e: ^Engine) {
	for &en in e.shaped {
		if en.valid && en.glyphs != nil {
			delete(en.glyphs, e.allocator)
		}
		en = {}
	}
	e.shape_tick = 0
	e.shape_fonts = 0
}
