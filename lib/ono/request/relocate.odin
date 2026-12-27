package request

// Reloc describes the old and new request head ranges.
Reloc :: struct {
	active:   bool,
	lo:       uintptr,
	hi:       uintptr,
	new_base: uintptr,
}

// relocate_string moves an in-range string into the copied request head.
relocate_string :: proc(s: ^string, rel: Reloc) {
	if !rel.active || len(s^) == 0 {
		return
	}
	p := uintptr(raw_data(s^))
	n := uintptr(len(s^))
	if p < rel.lo || p >= rel.hi || n > rel.hi - p {
		return
	}
	q := rel.new_base + (p - rel.lo)
	s^ = transmute(string)(([^]u8)(q)[:len(s^)])
}
