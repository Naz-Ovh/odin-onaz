// Paragraph shaping cache: caller-owned copies of shaped
// clusters/advances for plain paragraph layout. Four-entry LRU
// keyed by exact text bytes, pixel size, bold and font-set size.
package text

import "base:runtime"

// PARA_SHAPE_CACHE_MAX bounds cached paragraph shapings per engine.
PARA_SHAPE_CACHE_MAX :: 4

// PARA_SHAPE_CACHE_CLUSTER_MAX refuses longer paragraphs.
PARA_SHAPE_CACHE_CLUSTER_MAX :: 16384

// Para_Shape_Cache_Entry is one cached paragraph shaping;
// clusters/advances/text are engine-owned copies.
Para_Shape_Cache_Entry :: struct {
	valid:    bool,
	bold:     bool,
	hash:     u64,
	len_:     int,
	px:       i32,
	fonts:    int,
	tick:     u32,
	text:     []u8,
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
		   en.bold == e.bold && en.fonts == e.shape_fonts && string(en.text) == text {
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
		para_shape_cache_entry_free(e, en)
	}
	tx: []u8
	if len(text) > 0 {
		tx = make([]u8, len(text), e.allocator)
		if tx == nil {
			en.valid = false
			return
		}
		copy(tx, text)
	}
	cl: []Cluster
	if len(clusters) > 0 {
		cl = make([]Cluster, len(clusters), e.allocator)
		if cl == nil {
			if tx != nil {
				delete(tx, e.allocator)
			}
			en.valid = false
			return
		}
		copy(cl, clusters)
	}
	ad: []i32
	if len(advances) > 0 {
		ad = make([]i32, len(advances), e.allocator)
		if ad == nil {
			if tx != nil {
				delete(tx, e.allocator)
			}
			if cl != nil {
				delete(cl, e.allocator)
			}
			en.valid = false
			return
		}
		copy(ad, advances)
	}
	en^ = {}
	en.valid = true
	en.bold = e.bold
	en.hash = shape_hash64(text)
	en.len_ = len(text)
	en.px = e.px
	en.fonts = e.shape_fonts
	en.tick = para_shape_touch(e)
	en.text = tx
	en.clusters = cl
	en.advances = ad
	en.pm = pm
}

// para_shape_cache_entry_free releases one entry's owned copies.
@(private)
para_shape_cache_entry_free :: proc(e: ^Engine, en: ^Para_Shape_Cache_Entry) {
	if en.text != nil {
		delete(en.text, e.allocator)
	}
	if en.clusters != nil {
		delete(en.clusters, e.allocator)
	}
	if en.advances != nil {
		delete(en.advances, e.allocator)
	}
	en^ = {}
}

// para_shape_cache_clear frees every cached shaping (unload).
@(private)
para_shape_cache_clear :: proc(e: ^Engine) {
	for &en in e.pshaped {
		para_shape_cache_entry_free(e, &en)
	}
	e.pshape_tick = 0
}
