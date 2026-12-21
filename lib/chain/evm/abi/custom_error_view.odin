package abi

// Typed custom-error decoding over a borrowed sorted error selector index.
// Definition/inputs/names borrow immutable index definitions while decoded
// argument values are owned by the caller and released with
// custom_error_view_destroy using the same allocator. Unknown/ambiguous
// selectors, standard errors and malformed data never guess a definition.

Custom_Error_View_Status :: enum u8 {
	Ok,
	Empty,
	Short,
	Standard_Error,
	Standard_Panic,
	Unknown_Selector,
	Ambiguous_Selector,
	Invalid_Index,
	Malformed,
	Alloc_Failed,
}

Custom_Error_View :: struct {
	definition: ^Abi_Error,
	inputs:     []Abi_Param,
	values:     []Abi_Value,
	selector:   [4]u8,
	error:      Error,
}

@(private, require_results)
custom_error_lookup_status :: proc(status: Selector_Status) -> Custom_Error_View_Status {
	switch status {
	case .Unknown:
		return .Unknown_Selector
	case .Ambiguous:
		return .Ambiguous_Selector
	case .Found:
		return .Ok
	case .Invalid_Selector:
		return .Malformed
	case .Invalid_Definition, .Invalid_Index, .Buffer_Too_Small, .Aliasing:
		return .Invalid_Index
	}
	return .Invalid_Index
}

// custom_error_view_decode classifies revert data before resolving custom
// definitions. Standard Error/Panic data is validated by revert_view_parse;
// custom arguments are strictly validated and decoded by committed
// calldata_decode_inputs. Borrowed fields remain valid while index definitions
// are alive and unchanged; values are owned and require explicit destruction.
@(require_results)
custom_error_view_decode :: proc(
	index: ^Error_Selector_Index,
	data: []u8,
	allocator := context.allocator,
) -> (Custom_Error_View, Custom_Error_View_Status) {
	parsed := revert_view_parse(data)
	switch parsed.kind {
	case .Empty:
		return Custom_Error_View{}, .Empty
	case .Short:
		return Custom_Error_View{error = .Input_Too_Short}, .Short
	case .Error_String:
		return Custom_Error_View{}, .Standard_Error
	case .Panic:
		return Custom_Error_View{}, .Standard_Panic
	case .Malformed:
		return Custom_Error_View{}, .Malformed
	case .Custom:
	}

	selector: [4]u8
	copy(selector[:], data[:SELECTOR_BYTES])
	definition, lookup := selector_index_lookup_error(index, selector[:])
	if lookup != .Found {
		return Custom_Error_View{}, custom_error_lookup_status(lookup)
	}
	values, derr := calldata_decode_inputs(
		definition.inputs, data, SELECTOR_BYTES, allocator,
	)
	if derr != .None {
		status: Custom_Error_View_Status = .Malformed
		if derr == .Alloc_Failed {
			status = .Alloc_Failed
		}
		return Custom_Error_View{error = derr}, status
	}
	return Custom_Error_View{
		definition = definition,
		inputs = definition.inputs,
		values = values,
		selector = selector,
	}, .Ok
}

// custom_error_view_param_name returns a borrowed parameter name from the
// resolved definition, or false for a zero view or out-of-range ordinal.
@(require_results)
custom_error_view_param_name :: proc(
	view: ^Custom_Error_View,
	ordinal: int,
) -> (string, bool) {
	if view == nil || view.definition == nil || ordinal < 0 || ordinal >= len(view.inputs) {
		return "", false
	}
	return view.inputs[ordinal].name, true
}

// custom_error_view_destroy releases owned argument values and zeroes the view;
// borrowed index definitions and input names are not freed. Safe on nil/zero and
// idempotent after a prior destroy.
custom_error_view_destroy :: proc(view: ^Custom_Error_View, allocator := context.allocator) {
	if view == nil {
		return
	}
	if len(view.values) > 0 {
		values_destroy(view.values, allocator)
	}
	view^ = {}
}
