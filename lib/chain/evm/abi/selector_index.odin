package abi

import "core:slice"

// Caller-owned sorted 8-byte selector index. Build fills and sorts entries in
// place; the typed index binds the exact borrowed immutable definition slice
// for its lifetime. Lookups never accept a second Contract_Abi and allocate
// no heap memory.

SELECTOR_INDEX_ENTRY_BYTES :: 8

// Selector_Entry is one sorted index entry: 4-byte selector plus definition
// ordinal. Ordinals are checked before addressing the bound definitions.
Selector_Entry :: struct {
	selector: [4]u8,
	ordinal:  u32,
}

#assert(size_of(Selector_Entry) == SELECTOR_INDEX_ENTRY_BYTES)

// Function_Selector_Index binds borrowed immutable function definitions to
// caller-owned sorted entries. Both slices must outlive every copy of the index
// and remain unmodified while it is used.
Function_Selector_Index :: struct {
	definitions: []Abi_Function,
	entries:     []Selector_Entry,
}

// Error_Selector_Index binds borrowed immutable custom error definitions to
// caller-owned sorted entries with the same lifetime and non-aliasing rules.
Error_Selector_Index :: struct {
	definitions: []Abi_Error,
	entries:     []Selector_Entry,
}

@(private, require_results)
selector_build_storage_aliases :: proc(
	definitions: rawptr,
	definitions_len: uintptr,
	entries: []Selector_Entry,
	scratch: []u8,
) -> bool {
	entries_ptr := raw_data(entries)
	entries_len := uintptr(len(entries)) * uintptr(size_of(Selector_Entry))
	scratch_ptr := raw_data(scratch)
	scratch_len := uintptr(len(scratch))
	return selector_ranges_overlap(definitions, definitions_len, entries_ptr, entries_len) ||
		selector_ranges_overlap(definitions, definitions_len, scratch_ptr, scratch_len) ||
		selector_ranges_overlap(entries_ptr, entries_len, scratch_ptr, scratch_len)
}

@(private)
selector_entry_less :: proc(a, b: Selector_Entry) -> bool {
	for i in 0 ..< SELECTOR_BYTES {
		if a.selector[i] != b.selector[i] {
			return a.selector[i] < b.selector[i]
		}
	}
	return a.ordinal < b.ordinal
}

@(private, require_results)
selector_build_entries :: proc(
	definitions: []$D,
	entries: []Selector_Entry,
	scratch: []u8,
) -> Selector_Index_Status {
	if len(definitions) != len(entries) ||
		u64(len(definitions)) > u64(max(u32)) {
		return .Invalid_Index
	}
	if selector_build_storage_aliases(
		raw_data(definitions),
		uintptr(len(definitions)) * uintptr(size_of(D)),
		entries,
		scratch,
	) {
		return .Aliasing
	}
	required, required_status := selector_required_scratch_defs(definitions)
	if required_status != .Ok {
		return required_status
	}
	if len(scratch) < required {
		return .Buffer_Too_Small
	}
	for i in 0 ..< len(definitions) {
		selector, err := selector_from_definition(
			definitions[i].name, definitions[i].inputs, scratch,
		)
		if err != .None {
			return selector_index_status_from_error(err)
		}
		entries[i] = Selector_Entry{selector = selector, ordinal = u32(i)}
	}
	slice.sort_by(entries, selector_entry_less)
	return .Ok
}

// selector_index_build_functions builds a typed function index from immutable
// borrowed definitions and caller-owned entries. On any failure a zero index is
// returned; all failure checks happen before entries are written. Contract:
// scratch must not overlap the definitions or entries slices or anything they
// reference; overlap with referenced memory is caller misuse and is not detected.
@(require_results)
selector_index_build_functions :: proc(
	definitions: []Abi_Function,
	entries: []Selector_Entry,
	scratch: []u8,
) -> (Function_Selector_Index, Selector_Index_Status) {
	status := selector_build_entries(definitions, entries, scratch)
	if status != .Ok {
		return {}, status
	}
	return Function_Selector_Index{definitions = definitions, entries = entries}, .Ok
}

// selector_index_build_errors builds a typed custom-error index with the same
// caller-owned storage and failure semantics as selector_index_build_functions,
// including the scratch non-overlap contract.
@(require_results)
selector_index_build_errors :: proc(
	definitions: []Abi_Error,
	entries: []Selector_Entry,
	scratch: []u8,
) -> (Error_Selector_Index, Selector_Index_Status) {
	status := selector_build_entries(definitions, entries, scratch)
	if status != .Ok {
		return {}, status
	}
	return Error_Selector_Index{definitions = definitions, entries = entries}, .Ok
}

@(private, require_results)
selector_index_lookup :: proc(
	definitions: []$D,
	entries: []Selector_Entry,
	selector: []u8,
) -> (int, Selector_Status) {
	target, selector_ok := selector_target_bytes(selector)
	if !selector_ok {
		return 0, .Invalid_Selector
	}
	if len(entries) != len(definitions) {
		return 0, .Invalid_Index
	}
	lo, hi := 0, len(entries)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		entry_sel := entries[mid].selector
		less := false
		for i in 0 ..< SELECTOR_BYTES {
			if entry_sel[i] != target[i] {
				less = entry_sel[i] < target[i]
				break
			}
		}
		if less {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo >= len(entries) || entries[lo].selector != target {
		return 0, .Unknown
	}
	matches := 0
	match_index := 0
	for i := lo; i < len(entries) && entries[i].selector == target; i += 1 {
		ordinal := entries[i].ordinal
		if u64(ordinal) >= u64(len(definitions)) {
			return 0, .Invalid_Index
		}
		matches += 1
		if matches == 1 {
			match_index = int(ordinal)
		}
	}
	switch matches {
	case 1:
		return match_index, .Found
	case:
		return 0, .Ambiguous
	}
}

// selector_index_lookup_function returns a borrowed unique function from the
// index's bound definitions; it never accepts a second Contract_Abi. The exact
// four-byte selector is required; unknown, ambiguous collisions, corrupt index
// lengths and out-of-range ordinals are reported distinctly.
@(require_results)
selector_index_lookup_function :: proc(
	index: ^Function_Selector_Index,
	selector: []u8,
) -> (^Abi_Function, Selector_Status) {
	if len(selector) != SELECTOR_BYTES {
		return nil, .Invalid_Selector
	}
	if index == nil {
		return nil, .Invalid_Index
	}
	ordinal, status := selector_index_lookup(index.definitions, index.entries, selector)
	if status == .Found {
		return &index.definitions[ordinal], status
	}
	return nil, status
}

// selector_index_lookup_error returns a borrowed unique custom error from the
// index's bound definitions; it never accepts a second Contract_Abi.
@(require_results)
selector_index_lookup_error :: proc(
	index: ^Error_Selector_Index,
	selector: []u8,
) -> (^Abi_Error, Selector_Status) {
	if len(selector) != SELECTOR_BYTES {
		return nil, .Invalid_Selector
	}
	if index == nil {
		return nil, .Invalid_Index
	}
	ordinal, status := selector_index_lookup(index.definitions, index.entries, selector)
	if status == .Found {
		return &index.definitions[ordinal], status
	}
	return nil, status
}
