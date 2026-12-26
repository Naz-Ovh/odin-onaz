package client

// Shared byte-range overlap check for checked encoders, decoders and scratch buffers.

@(private, require_results)
ranges_overlap :: proc(a: rawptr, a_len: int, b: rawptr, b_len: int) -> bool {
	if a == nil || b == nil || a_len <= 0 || b_len <= 0 {
		return false
	}
	ap := uintptr(a)
	bp := uintptr(b)
	al := uintptr(a_len)
	bl := uintptr(b_len)
	if ap <= bp {
		return bp - ap < al
	}
	return ap - bp < bl
}
