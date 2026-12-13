#+build windows
package platform

import "base:intrinsics"
import "core:testing"

// Provider this-adjustment tests (M3 R2, windows-only: the
// provider struct holds win.HWND). Portable layout pins
// live in a11y_windows_layout_test.odin.

@(test)
test_uia_provider_subobject_offsets :: proc(t: ^testing.T) {
	// This-adjustment correctness: each sub-object offset is
	// where QI points; a11y_uia_self subtracts it. Pin the
	// arithmetic (interfaces are pointer-sized vtables, so
	// offsets are multiples of the vtable sizes summed).
	simple_end := offset_of(A11y_Uia_Provider, if_fragment)
	testing.expect_value(t, simple_end, uintptr(size_of(A11y_Uia_Simple_Vtable)))
	testing.expect_value(t, offset_of(A11y_Uia_Provider, if_root), uintptr(simple_end + size_of(A11y_Uia_Fragment_Vtable)))
	testing.expect_value(t, offset_of(A11y_Uia_Provider, if_invoke), uintptr(offset_of(A11y_Uia_Provider, if_root) + size_of(A11y_Uia_Root_Vtable)))
	// Self-recovery round trip on a stack provider value.
	p: A11y_Uia_Provider
	intrinsics.atomic_store_explicit(&p.refcount, u32(7), .Relaxed)
	got_frag := a11y_uia_self(rawptr(&p.if_fragment), offset_of(A11y_Uia_Provider, if_fragment))
	testing.expect(t, got_frag == &p, "fragment self recovers payload")
	got_inv := a11y_uia_self(rawptr(&p.if_invoke), offset_of(A11y_Uia_Provider, if_invoke))
	testing.expect(t, got_inv == &p, "invoke self recovers payload")
	got_stop := a11y_uia_self(rawptr(&p.if_grid_item), offset_of(A11y_Uia_Provider, if_grid_item))
	testing.expect(t, got_stop == &p, "grid_item self recovers payload")
	testing.expect(t, a11y_uia_self(nil, 0) == nil, "nil self is nil")
}
