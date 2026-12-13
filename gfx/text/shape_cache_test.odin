#+build linux
// PF2 shaped-run cache: repeated measure/draw shaping of the
// same line reuses the engine-owned glyphs (identical slice),
// the owning shape() still returns an independent copy, and a
// pixel-size change shapes fresh.
#+private
package text

import "core:testing"

@(test)
test_shape_cache_borrowed_hit :: proc(t: ^testing.T) {
	e: Engine
	err := load(&e)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer unload(&e)
	testing.expect_value(t, set_pixel_size(&e, 16), nil)
	g1, err1 := shape_borrowed(&e, "cached line")
	testing.expect(t, err1 == nil && len(g1) > 0, "first shaping succeeds")
	if err1 != nil || len(g1) == 0 {
		return
	}
	g2, err2 := shape_borrowed(&e, "cached line")
	testing.expect(t, err2 == nil && len(g2) == len(g1), "second shaping succeeds")
	testing.expect(t, rawptr(&g2[0]) == rawptr(&g1[0]), "second shaping is the cached slice")
	// The owning entry point copies: equal glyphs, other storage.
	owned, err3 := shape(&e, "cached line")
	defer delete(owned)
	testing.expect(t, err3 == nil && len(owned) == len(g1), "owning shape copies the cache hit")
	if err3 == nil && len(owned) > 0 {
		testing.expect(t, rawptr(&owned[0]) != rawptr(&g1[0]), "owning shape is independent storage")
		testing.expect_value(t, owned[0].advance, g1[0].advance)
	}
	// Different text and different size miss the cache.
	g3, err4 := shape_borrowed(&e, "other line")
	testing.expect(t, err4 == nil && len(g3) > 0, "different text shapes fresh")
	w1, merr1 := measure(&e, "cached line")
	w2, merr2 := measure(&e, "cached line")
	testing.expect(t, merr1 == nil && merr2 == nil && w1 == w2 && w1 > 0, "measure stable across cache hits")
	testing.expect_value(t, set_pixel_size(&e, 24), nil)
	g4, err5 := shape_borrowed(&e, "cached line")
	testing.expect(t, err5 == nil && len(g4) == len(g1), "resized shaping succeeds")
	if err5 == nil && len(g4) > 0 {
		testing.expect(t, rawptr(&g4[0]) != rawptr(&g1[0]), "pixel size change re-shapes")
	}
	// Paragraph shaping cache: identical clusters/advances on
	// the second layout_paragraph of the same text.
	testing.expect_value(t, set_pixel_size(&e, 16), nil)
	cl1, ad1, _, serr1 := shape_paragraph(&e, "wrap me please wrap me", context.temp_allocator)
	testing.expect(t, serr1 == nil && len(cl1) > 0, "paragraph shaping succeeds")
	if serr1 != nil {
		return
	}
	defer delete(cl1, context.temp_allocator)
	defer delete(ad1, context.temp_allocator)
	cl2, ad2, _, serr2 := shape_paragraph(&e, "wrap me please wrap me", context.temp_allocator)
	testing.expect(t, serr2 == nil && len(cl2) == len(cl1) && len(ad2) == len(ad1), "paragraph cache hit shape matches")
	if serr2 != nil {
		return
	}
	defer delete(cl2, context.temp_allocator)
	defer delete(ad2, context.temp_allocator)
	same := len(cl2) == len(cl1)
	for i in 0..<len(cl1) {
		if serr2 == nil && (cl2[i] != cl1[i] || ad2[i] != ad1[i]) {
			same = false
		}
	}
	testing.expect(t, same, "paragraph cache copies are identical")
}
