// Caller-owned row selection sets for list/table (U6).
// The model is virtual (10k+ rows): selection lives in the
// caller's bitset, never per-row storage in the core. The
// core queries/mutates only rows it handles (clicks, keys,
// visible paint) through Selection_Iface callbacks.
package ui

// Selection_Iface is the caller-owned selection store.
// contains reports membership; set_row toggles one row;
// set_range fills or clears [lo, hi] inclusive; clear_all
// empties the set. ctx is caller data (the bitset owner).
Selection_Iface :: struct {
	ctx:       rawptr,
	contains:  proc(ctx: rawptr, row: int) -> bool,
	set_row:   proc(ctx: rawptr, row: int, selected: bool),
	set_range: proc(ctx: rawptr, lo: int, hi: int, selected: bool),
	clear_all: proc(ctx: rawptr),
}

// sel_contains is nil-safe membership.
sel_contains :: proc(sel: Selection_Iface, row: int) -> bool {
	if sel.contains == nil {
		return false
	}
	return sel.contains(sel.ctx, row)
}

// Bitset_Sel is the ready-made caller store: one bit per row
// over caller bytes (ceil(rows/8) bytes; 10k rows = 1250 B).
// Zero value is empty; init binds storage (never grown).
Bitset_Sel :: struct {
	bits: []u8,
	rows: int,
}

bitset_sel_init :: proc(s: ^Bitset_Sel, bits: []u8, rows: int) {
	if s == nil {
		return
	}
	s.bits = bits
	s.rows = max(0, rows)
	for i in 0..<len(s.bits) {
		s.bits[i] = 0
	}
}

bitset_sel_len :: proc(rows: int) -> int {
	if rows <= 0 {
		return 0
	}
	return (rows + 7) / 8
}

bitset_sel_contains_p :: proc(ctx: rawptr, row: int) -> bool {
	s := cast(^Bitset_Sel)ctx
	if s == nil || row < 0 || row >= s.rows {
		return false
	}
	bi := row / 8
	if bi < 0 || bi >= len(s.bits) {
		return false
	}
	return (s.bits[bi] >> uint(row % 8)) & 1 == 1
}

bitset_sel_set_row_p :: proc(ctx: rawptr, row: int, selected: bool) {
	s := cast(^Bitset_Sel)ctx
	if s == nil || row < 0 || row >= s.rows {
		return
	}
	bi := row / 8
	if bi < 0 || bi >= len(s.bits) {
		return
	}
	bit := u8(1 << uint(row % 8))
	if selected {
		s.bits[bi] |= bit
	} else {
		s.bits[bi] &= ~bit
	}
}

bitset_sel_set_range_p :: proc(ctx: rawptr, lo_in: int, hi_in: int, selected: bool) {
	s := cast(^Bitset_Sel)ctx
	if s == nil {
		return
	}
	lo := clamp(lo_in, 0, max(0, s.rows - 1))
	hi := clamp(hi_in, lo, max(0, s.rows - 1))
	if s.rows <= 0 {
		return
	}
	for r in lo..=hi {
		bitset_sel_set_row_p(ctx, r, selected)
	}
}

bitset_sel_clear_p :: proc(ctx: rawptr) {
	s := cast(^Bitset_Sel)ctx
	if s == nil {
		return
	}
	for i in 0..<len(s.bits) {
		s.bits[i] = 0
	}
}

// bitset_sel_iface packages a Bitset_Sel as a Selection_Iface.
bitset_sel_iface :: proc(s: ^Bitset_Sel) -> Selection_Iface {
	return Selection_Iface{ctx = s, contains = bitset_sel_contains_p, set_row = bitset_sel_set_row_p, set_range = bitset_sel_set_range_p, clear_all = bitset_sel_clear_p}
}

// sel_count_rows counts set rows in [0, rows) (caller-side
// helper for feedback; O(rows/8), never called per frame).
sel_count_rows :: proc(sel: Selection_Iface, rows: int) -> int {
	n := 0
	for r in 0..<max(0, rows) {
		if sel_contains(sel, r) {
			n += 1
		}
	}
	return n
}

