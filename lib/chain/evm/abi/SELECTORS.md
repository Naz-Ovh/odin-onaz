# Selector lookup and caller-owned sorted index

`selector.odin` and `selector_index.odin` add opt-in selector-aware lookup for
existing `Contract_Abi` definitions. Existing ABI APIs and `Contract_Abi` are
unchanged: there is no automatic indexing, no hidden cache, no global state,
and no default memory cost unless the caller builds an index. All selector
procs are allocation-free and use caller-owned scratch where canonicalization
is required.

## API

```odin
Selector_Entry :: struct {
	selector: [4]u8,
	ordinal:  u32,
}
#assert(size_of(Selector_Entry) == 8)

Function_Selector_Index :: struct {
	definitions: []Abi_Function, // borrowed immutable exact slice
	entries:     []Selector_Entry, // caller-owned sorted entries
}
Error_Selector_Index :: struct {
	definitions: []Abi_Error,
	entries:     []Selector_Entry,
}

Selector_Index_Status :: enum {
	Ok, Invalid_Definition, Invalid_Index, Buffer_Too_Small, Aliasing,
}
Selector_Status :: enum {
	Unknown, Found, Ambiguous, Invalid_Selector, Invalid_Definition,
	Invalid_Index, Buffer_Too_Small, Aliasing,
}
```

Scratch sizing and one-off lookup:

```odin
selector_functions_required_scratch(functions: []Abi_Function) -> (int, Selector_Index_Status)
selector_errors_required_scratch(errors: []Abi_Error) -> (int, Selector_Index_Status)
selector_lookup_function(c: ^Contract_Abi, selector: []u8, scratch: []u8) -> (^Abi_Function, Selector_Status)
selector_lookup_error(c: ^Contract_Abi, selector: []u8, scratch: []u8) -> (^Abi_Error, Selector_Status)
```

Sorted index build and lookup:

```odin
selector_index_build_functions(
	definitions: []Abi_Function,
	entries: []Selector_Entry,
	scratch: []u8,
) -> (Function_Selector_Index, Selector_Index_Status)

selector_index_build_errors(
	definitions: []Abi_Error,
	entries: []Selector_Entry,
	scratch: []u8,
) -> (Error_Selector_Index, Selector_Index_Status)

selector_index_lookup_function(
	index: ^Function_Selector_Index,
	selector: []u8,
) -> (^Abi_Function, Selector_Status)

selector_index_lookup_error(
	index: ^Error_Selector_Index,
	selector: []u8,
) -> (^Abi_Error, Selector_Status)
```

## Usage

One-off lookup (no index allocation; caller scratch exact or larger):

```odin
required, req_status := abi.selector_functions_required_scratch(contract.functions)
if req_status != .Ok {
	return // invalid definition in the ABI
}
scratch_buf: [64]u8
if required > len(scratch_buf) {
	return // provide a larger caller buffer
}
sel := abi.function_selector("transfer(address,uint256)")
fn, status := abi.selector_lookup_function(&contract, sel[:], scratch_buf[:required])
switch status {
case .Found:    // fn points into contract.functions
case .Unknown:  // no definition matches
case .Ambiguous: // two or more definitions share the 4-byte selector
case .Invalid_Selector: // selector slice length is not exactly 4
case .Invalid_Definition, .Invalid_Index, .Buffer_Too_Small, .Aliasing:
}
```

Sorted index build and repeated lookup:

```odin
required, req_status := abi.selector_functions_required_scratch(contract.functions)
entries: [64]abi.Selector_Entry
scratch: [256]u8
if req_status != .Ok || len(contract.functions) > len(entries) || required > len(scratch) {
	return // reject invalid definitions or provide larger buffers
}
index, build_status := abi.selector_index_build_functions(
	contract.functions, entries[:len(contract.functions)], scratch[:required],
)
if build_status != .Ok {
	return // no usable index
}
sel := abi.function_selector("setItems((address,uint256)[],string)")
fn, status := abi.selector_index_lookup_function(&index, sel[:])
// index is bound to contract.functions; no Contract_Abi is passed here
index = {} // release borrowed references before reusing entries storage
```

Errors use the corresponding `selector_*_errors*` procs and return borrowed
`^Abi_Error` pointers. Required-scratch queries return `0, .Ok` for empty
definition slices. The required count is the exact maximum canonical signature
byte length across the definitions, including tuple components, arrays, and
aliases (`uint`/`int` expand like existing `append_canonical`).

## Lookup semantics

- Selector input is borrowed and must contain exactly four bytes. `nil`, empty,
  truncated, or oversized slices return `Invalid_Selector` before touching any
  definitions.
- Canonical signatures reuse existing `valid_sig_name`, `validate_type`,
  `append_canonical` (including nested tuples/arrays), and `function_selector`.
  Malformed names/types return `Invalid_Definition`.
- `Found` requires exactly one matching definition and returns a borrowed
  pointer into the index's bound definitions (or the contract slice for one-off
  lookup). Overloads are selected only by their exact selector.
- `Unknown` means zero matches. `Ambiguous` means two or more valid definitions
  match, including real 4-byte selector collisions and duplicate definitions;
  no first match or implicit overload is ever returned.
- Index entries sort lexicographically by selector, then ordinal. Lookup does a
  lower-bound binary search and scans the contiguous equal-selector range.
- Every index entry's `ordinal` is checked against `len(index.definitions)`
  before pointer calculation; out-of-range ordinals and mismatched entry/
  definition lengths return `Invalid_Index`. A nil index pointer returns
  `Invalid_Index`; a zero-value index has zero definitions/entries and returns
  `Unknown` for a valid selector.
- One-off `scratch` too small for a definition returns `Buffer_Too_Small`; there
  is no silent allocation fallback. Index lookup needs no scratch.

## Build failure and publication

`selector_index_build_functions` and `selector_index_build_errors` preflight all
fallible conditions before writing any entry: entry length must equal definition
length and fit `u32` ordinals, storage must not alias, every definition must be
valid, and `scratch` must be at least the exact required length. After preflight
the selectors are written and sorted in place without failure paths.

All returned build errors occur during preflight before any entry is written:
the builder returns a **zero typed index** (no bound definitions or entries) and
leaves caller `entries` unchanged. No partial index is published. After
preflight, selector writes and in-place sorting cannot fail for immutable
validated definitions. A caller that retains an older valid index while calling
build on the same entry storage is violating the lifetime rules below.

## Lifetimes and non-aliasing

- **Definitions are borrowed and immutable.** `Function_Selector_Index` binds
  the exact `[]Abi_Function` slice passed to the builder for its lifetime;
  `Error_Selector_Index` binds the exact `[]Abi_Error` slice. The slices and
  memory reachable from them (names, parameter/type allocations) must stay
  alive and unmodified while any copy of the index is used. Lookup never
  accepts a second `Contract_Abi`; it resolves only the bound slice.
- **Entries are caller-owned.** They must have exactly the same length as the
  bound definitions and remain alive, sorted, and unmodified while any index
  references them. Do not reuse or overwrite the entries buffer for another
  build until every live copy of the old index is discarded (`index = {}` or
  equivalent). Do not share an entries buffer between independently mutated
  indices.
- **Scratch is transient and disjoint.** Scratch is read/written only during a
  single one-off lookup or index build and is never retained; it may be reused
  or overwritten immediately after the call returns. Scratch must not overlap
  the definition slice/its reachable allocations, entries storage, contract
  storage, or the index variable. Top-level slice overlap with definitions,
  entries, or contract function/error arrays is rejected with `Aliasing`;
  callers must also ensure no overlap with nested owned memory.
- **Results are borrowed.** Returned `^Abi_Function`/`^Abi_Error` pointers point
  into the bound definitions and are valid only while those definitions stay
  alive and unmodified. Zeroing an index releases only its slice references; it
  never frees caller storage.
- Type fields are exposed for value construction/zeroing but must be treated as
  read-only after build; do not edit `definitions`, `entries`, or `ordinal`
  fields of a published index.

## Tests

`selector_test.odin` covers real collision `burn(uint256)` /
`collate_propagate_storage(bytes16)`, reversed and duplicate collisions,
overloads, function/error namespace separation, tuple/array/alias
canonicalization, exact scratch sizing, malformed/truncated selectors and
definitions, preflight build failures leaving entries untouched and returning a
zero index, aliasing rejection, corrupt ordinal/length `Invalid_Index`, scratch
overwrite/reuse lifetimes, and zero-heap tracking.

```sh
odin test lib/chain/evm/abi -collection:onaz=lib \
  -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param \
  -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do \
  -warnings-as-errors -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```

## Measured baseline

Scratch harness `/tmp/opencode/r6-selectors-final`, release flags
`-o:speed -lto:thin -min-link-libs`; native Linux amd64 and `js_wasm32` in
Node. Three runs, medians; native wall matched process CPU, WASM CPU is `n/a`
so wall is reported. Workloads use 1/8/64/512 function or error definitions
with tuple-array/string signatures and fixed 6-byte names; smallest required
scratch is **34 bytes** for functions and **27 bytes** for errors.

Sizes: each index entry is exactly **8 bytes** (`4n` bytes for `n` entries; 8,
64, 512, 4096 bytes for 1/8/64/512). Index structs store only borrowed slice
headers and add no heap allocation.

| Entries | Index bytes | Native index ns/op | Native one-off ns/op | WASM index ns/op | WASM one-off ns/op | Native build us | WASM build us |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 8 | 9.7 | 1,066 | 19.5 | 1,669 | 1.04 | 2.01 |
| 8 | 64 | 17.5 | 7,709 | 25.1 | 13,443 | 8.36 | 13.79 |
| 64 | 512 | 22.0 | 61,826 | 33.9 | 103,731 | 66.15 | 109.54 |
| 512 | 4,096 | 32.2 | 494,788 | 48.5 | 826,651 | 530.22 | 884.48 |

Custom-error paths tracked the same curve (512 entries: index `32.7 ns` native
/ `49.7 ns` WASM; one-off `479.8 us` native / `814.9 us` WASM; build `522 us`
native / `877 us` WASM).

`core:mem.Tracking_Allocator` over 100 iterations of required scratch query +
index build + index lookup + one-off lookup at 512 definitions:
**0 allocations, 0 requested bytes, 0 peak bytes, 0 remaining, 0 leaks/bad
frees** on both native and `js_wasm32`.

Measurements are single-threaded on an unpinned shared host; use them for
order-of-magnitude tradeoffs, not cross-host rankings. Index build pays
canonicalization once; one-off lookup pays it on every call, so repeated
lookups favor the index, while a single one-off lookup does not need the index
storage or sort.
